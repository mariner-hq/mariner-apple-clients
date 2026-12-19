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
    /// Server membership filter value (`kind in ["movie", "tv"]`, `library in [...]`).
    case textList([String])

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
        case let .textList(value):
            try container.encode("text_list", forKey: .type)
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

    public init(json: JSONValue?) {
        self = Self.splitRules(json).filter
    }

    /// Only top-level AND children are independent. Treat OR and nested
    /// groups as indivisible predicates, even if they contain known fields.
    static func conjuncts(_ json: JSONValue?) -> [JSONValue] {
        guard let json, json != .null else { return [] }
        guard case let .object(group) = json, group.count == 3,
              group["kind"] == .string("group"), group["conjunction"] == .string("and"),
              case let .array(children)? = group["children"] else { return [json] }
        return children
    }

    static func splitRules(_ json: JSONValue?) -> (filter: BrowseFilter, retained: [JSONValue]) {
        var filter = BrowseFilter()
        var retained: [JSONValue] = []
        for clause in conjuncts(json) {
            if !filter.absorb(clause) { retained.append(clause) }
        }
        return (filter, retained)
    }

    private mutating func absorb(_ clause: JSONValue) -> Bool {
        guard case let .object(node) = clause, node.count == 4, node["kind"] == .string("clause"),
              case let .object(typed)? = node["value"], typed.count == 2,
              let value = typed["value"] else { return false }
        let number = value.doubleValue.flatMap(Int.init(exactly:))
        switch (node["field"]?.stringValue, node["operator"]?.stringValue, typed["type"]?.stringValue) {
        case ("kind", "eq", "text") where kind == nil:
            guard let text = value.stringValue, !text.isEmpty else { return false }
            kind = text
        case ("watched", "eq", "bool") where watched == nil:
            guard let flag = value.boolValue else { return false }
            watched = flag
        case ("added_within_days", "eq", "number") where addedWithinDays == nil:
            guard let number, number > 0 else { return false }
            addedWithinDays = number
        case ("rating", "gte", "number") where minimumRating == nil:
            guard let number else { return false }
            minimumRating = number
        case ("year", "gte", "number") where minimumYear == nil:
            guard let number else { return false }
            minimumYear = number
        default: return false
        }
        return true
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

public extension BrowseFilterNode {
    /// Converts the encodable tree into a `JSONValue` for saved playlists.
    var jsonValue: JSONValue? {
        let encoder = JSONEncoder()
        let data: Data
        do {
            data = try encoder.encode(self)
        } catch {
            MarinerLog.store.error("Browse filter tree could not be encoded as JSON")
            return nil
        }
        do {
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            MarinerLog.store.error("Browse filter tree could not be decoded into a JSON value")
            return nil
        }
    }
}
