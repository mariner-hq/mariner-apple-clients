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

/// `POST /api/v1/browse` preview body: one page with `limit: 1`, reading only
/// the total match count for a draft smart playlist. The server route and
/// filter/sort validation are shared with live browse.
public struct SmartPlaylistPreviewRequest: Encodable, Sendable, Hashable {
    public struct Scope: Encodable, Sendable, Hashable {
        public let kind = "all"

        public init() {}
    }

    public let scope: Scope
    public let filter: JSONValue?
    public let sorts: [String]
    public let offset: Int
    public let limit: Int

    public init(rules: JSONValue?, sorts: [String]) {
        scope = Scope()
        if let rules, rules != .null {
            filter = rules
        } else {
            filter = nil
        }
        self.sorts = sorts
        offset = 0
        limit = 1
    }

    private enum CodingKeys: String, CodingKey {
        case scope
        case filter
        case sorts
        case offset
        case limit
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(scope, forKey: .scope)
        try container.encodeIfPresent(filter, forKey: .filter)
        try container.encode(sorts, forKey: .sorts)
        try container.encode(offset, forKey: .offset)
        try container.encode(limit, forKey: .limit)
    }
}
