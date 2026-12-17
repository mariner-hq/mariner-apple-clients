import Foundation

public struct SmartPlaylist: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let rules: JSONValue
    public let sorts: [String]?
}

extension SmartPlaylist {
    private enum CodingKeys: CodingKey { case id, name, rules, sorts }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        rules = try container.decodeIfPresent(JSONValue.self, forKey: .rules) ?? .null
        // Responses use SortKeys.Display, requests use an array. Also accept
        // the array form understood by earlier Apple clients.
        if let tokens = try? container.decode(String.self, forKey: .sorts) {
            sorts = tokens.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        } else {
            sorts = try container.decodeIfPresent([String].self, forKey: .sorts)
        }
    }
}

/// A PUT replaces the entire definition, including rules and sorts the
/// native controls cannot express.
public struct SmartPlaylistDraft: Sendable {
    private let original: SmartPlaylist?
    private let initialFilter: BrowseFilter
    private let retained: [JSONValue]
    public var filter: BrowseFilter
    public var primarySort: String?

    public init(_ playlist: SmartPlaylist?) {
        original = playlist
        primarySort = playlist?.sorts?.first
        let split = BrowseFilter.splitRules(playlist?.rules)
        filter = split.filter
        initialFilter = split.filter
        retained = split.retained
    }

    public var retainedRuleCount: Int { retained.count }

    public var sorts: [String] {
        guard let primarySort else { return [] } // Explicit engine default.
        let originalSorts = original?.sorts ?? []
        if primarySort == originalSorts.first { return originalSorts }
        return [primarySort] + originalSorts.dropFirst().filter { $0 != primarySort }
    }

    public var rules: JSONValue {
        guard filter != initialFilter else { return original?.rules ?? .null }
        let children = retained + BrowseFilter.conjuncts(filter.node?.jsonValue)
        switch children.count {
        case 0: return .null
        case 1: return children[0]
        default:
            return .object(["kind": .string("group"), "conjunction": .string("and"),
                            "children": .array(children)])
        }
    }
}
