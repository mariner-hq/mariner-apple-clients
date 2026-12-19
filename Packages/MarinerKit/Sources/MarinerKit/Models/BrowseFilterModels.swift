import Foundation

public enum BrowseFilterConjunction: String, Codable, Sendable, CaseIterable, Identifiable {
    case and
    case or

    public var id: String { rawValue }
}

/// Verified server `FilterField` tokens. `added` is accepted by the server
/// compiler even though the Web UI exposes the other nineteen through URLs.
public enum BrowseFilterField: String, Codable, Sendable, CaseIterable, Identifiable {
    case title
    case kind
    case genre
    case year
    case rating
    case runtime
    case added
    case addedWithinDays = "added_within_days"
    case releaseDate = "release_date"
    case contentRating = "content_rating"
    case library
    case person
    case watched
    case unmatched
    case company
    case network
    case originalLanguage = "original_language"
    case country
    case marinerScore = "mariner_score"
    case providerScore = "provider_score"

    public var id: String { rawValue }
}

public enum BrowseFilterOperator: String, Codable, Sendable, CaseIterable, Identifiable {
    case eq
    case notEq = "not_eq"
    case gt
    case gte
    case lt
    case lte
    case inList = "in"
    case notIn = "not_in"
    case contains

    public var id: String { rawValue }
}

/// ScoreMetric values accepted by provider-score rules.
public enum BrowseScoreMetric: String, Codable, Sendable, CaseIterable, Identifiable {
    case userRating = "user_rating"
    case criticRating = "critic_rating"
    case popularity

    public var id: String { rawValue }
}

public enum BrowseFilterLimits {
    public static let maxDepth = 8
    public static let maxChildren = 256
    public static let maxListValues = 500
}

/// Why a filter tree would be rejected by the server (or omitted by the UI).
public enum BrowseFilterValidationIssue: Error, Equatable, Sendable {
    case unknownField(String)
    case unknownOperator(String)
    case unsupportedOperator(field: String, operator: String)
    case invalidValue(field: String)
    case emptyValue(field: String)
    case nonFiniteNumber(field: String)
    case outOfRange(field: String)
    case listTooLong(field: String)
    case unknownConjunction(String)
    case emptyGroup
    case groupTooWide
    case groupTooDeep
    case notANumber(field: String)
    case notAWholeNumber(field: String)
    case invalidProviderScore
}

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

    public static func clause(
        field: BrowseFilterField,
        op: BrowseFilterOperator,
        value: BrowseFilterValue
    ) -> BrowseFilterNode {
        .clause(field: field.rawValue, op: op.rawValue, value: value)
    }

    public static func group(
        conjunction: BrowseFilterConjunction,
        children: [BrowseFilterNode]
    ) -> BrowseFilterNode {
        .group(conjunction: conjunction.rawValue, children: children)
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

    /// Decodes an exact server-shaped filter node. Unknown shapes return nil so
    /// callers that edit saved rules can preserve the original JSON untouched.
    public init?(json: JSONValue) {
        guard case let .object(object) = json,
              let kind = object["kind"]?.stringValue else { return nil }
        switch kind {
        case "clause":
            guard object.count == 4,
                  let field = object["field"]?.stringValue,
                  let op = object["operator"]?.stringValue,
                  let rawValue = object["value"],
                  let value = Self.decodeValue(rawValue) else { return nil }
            self = .clause(field: field, op: op, value: value)
        case "group":
            guard object.count == 3,
                  let conjunction = object["conjunction"]?.stringValue,
                  let rawChildren = object["children"]?.arrayValue else { return nil }
            var children: [BrowseFilterNode] = []
            for child in rawChildren {
                guard let node = BrowseFilterNode(json: child) else { return nil }
                children.append(node)
            }
            self = .group(conjunction: conjunction, children: children)
        default:
            return nil
        }
    }

    private static func decodeValue(_ json: JSONValue) -> BrowseFilterValue? {
        guard case let .object(object) = json,
              object.count == 2,
              let type = object["type"]?.stringValue,
              let raw = object["value"] else { return nil }
        switch type {
        case "text":
            guard let text = raw.stringValue else { return nil }
            return .text(text)
        case "number":
            guard let number = raw.doubleValue, let int = Int(exactly: number) else { return nil }
            return .number(int)
        case "float":
            guard let number = raw.doubleValue else { return nil }
            return .float(number)
        case "bool":
            guard let flag = raw.boolValue else { return nil }
            return .bool(flag)
        case "text_list":
            guard let values = raw.arrayValue else { return nil }
            var strings: [String] = []
            for value in values {
                guard let text = value.stringValue else { return nil }
                strings.append(text)
            }
            return .textList(strings)
        case "provider_score":
            guard case let .object(payload) = raw,
                  payload.count == 3,
                  let provider = payload["provider"]?.stringValue,
                  let metric = payload["metric"]?.stringValue,
                  let threshold = payload["threshold"]?.doubleValue else { return nil }
            return .providerScore(provider: provider, metric: metric, threshold: threshold)
        default:
            return nil
        }
    }

    public var clauseCount: Int {
        switch self {
        case .clause: 1
        case let .group(_, children): children.reduce(0) { $0 + $1.clauseCount }
        }
    }

}

public enum BrowseFilterValue: Encodable, Sendable, Hashable {
    case text(String)
    case number(Int)
    case float(Double)
    case bool(Bool)
    /// Server membership filter value (`kind in ["movie", "tv"]`, `library in [...]`).
    case textList([String])
    /// Per-provider normalized score threshold (0-100).
    case providerScore(provider: String, metric: String, threshold: Double)

    private enum CodingKeys: String, CodingKey {
        case type
        case value
    }

    private struct ProviderScorePayload: Encodable {
        let provider: String
        let metric: String
        let threshold: Double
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
        case let .float(value):
            try container.encode("float", forKey: .type)
            try container.encode(value, forKey: .value)
        case let .bool(value):
            try container.encode("bool", forKey: .type)
            try container.encode(value, forKey: .value)
        case let .textList(value):
            try container.encode("text_list", forKey: .type)
            try container.encode(value, forKey: .value)
        case let .providerScore(provider, metric, threshold):
            try container.encode("provider_score", forKey: .type)
            try container.encode(
                ProviderScorePayload(provider: provider, metric: metric, threshold: threshold),
                forKey: .value
            )
        }
    }
}

/// A per-provider score bound. The default operator matches the Web filter
/// sheet (minimum threshold); persisted rules keep their comparison.
public struct BrowseProviderScoreFilter: Sendable, Hashable {
    public var provider: String
    public var metric: String
    public var threshold: Double
    public var op: BrowseFilterOperator

    public init(
        provider: String,
        metric: String = BrowseScoreMetric.userRating.rawValue,
        threshold: Double,
        op: BrowseFilterOperator = .gte
    ) {
        self.provider = provider
        self.metric = metric
        self.threshold = threshold
        self.op = op
    }
}

/// High-level browse filter controls. Every property maps deterministically to
/// the server's clause vocabulary; legacy single-value fields stay first in
/// encoded output so saved clients and smart playlists remain stable.
public struct BrowseFilter: Sendable, Hashable {
    public var conjunction: BrowseFilterConjunction
    public var kind: String?
    public var watched: Bool?
    public var addedWithinDays: Int?
    public var minimumRating: Int?
    public var minimumYear: Int?
    public var titleContains: String?
    public var kinds: [String]
    public var genres: [String]
    public var contentRatings: [String]
    public var libraries: [String]
    public var people: [String]
    public var yearFrom: Int?
    public var yearTo: Int?
    public var ratingMin: Double?
    public var ratingMax: Double?
    public var marinerScoreMin: Double?
    public var marinerScoreMax: Double?
    public var runtimeMin: Int?
    public var runtimeMax: Int?
    public var releaseDateFrom: Int?
    public var releaseDateTo: Int?
    public var unmatched: Bool?
    public var companyContains: String?
    public var networkContains: String?
    public var originalLanguage: String?
    public var country: String?
    public var providerScore: BrowseProviderScoreFilter?

    public init(
        conjunction: BrowseFilterConjunction = .and,
        kind: String? = nil,
        watched: Bool? = nil,
        addedWithinDays: Int? = nil,
        minimumRating: Int? = nil,
        minimumYear: Int? = nil,
        titleContains: String? = nil,
        kinds: [String] = [],
        genres: [String] = [],
        contentRatings: [String] = [],
        libraries: [String] = [],
        people: [String] = [],
        yearFrom: Int? = nil,
        yearTo: Int? = nil,
        ratingMin: Double? = nil,
        ratingMax: Double? = nil,
        marinerScoreMin: Double? = nil,
        marinerScoreMax: Double? = nil,
        runtimeMin: Int? = nil,
        runtimeMax: Int? = nil,
        releaseDateFrom: Int? = nil,
        releaseDateTo: Int? = nil,
        unmatched: Bool? = nil,
        companyContains: String? = nil,
        networkContains: String? = nil,
        originalLanguage: String? = nil,
        country: String? = nil,
        providerScore: BrowseProviderScoreFilter? = nil
    ) {
        self.conjunction = conjunction
        self.kind = kind
        self.watched = watched
        self.addedWithinDays = addedWithinDays
        self.minimumRating = minimumRating
        self.minimumYear = minimumYear
        self.titleContains = titleContains
        self.kinds = Self.normalizedList(kinds)
        self.genres = Self.normalizedList(genres)
        self.contentRatings = Self.normalizedList(contentRatings)
        self.libraries = Self.normalizedList(libraries)
        self.people = Self.normalizedList(people)
        self.yearFrom = yearFrom
        self.yearTo = yearTo
        self.ratingMin = ratingMin
        self.ratingMax = ratingMax
        self.marinerScoreMin = marinerScoreMin
        self.marinerScoreMax = marinerScoreMax
        self.runtimeMin = runtimeMin
        self.runtimeMax = runtimeMax
        self.releaseDateFrom = releaseDateFrom
        self.releaseDateTo = releaseDateTo
        self.unmatched = unmatched
        self.companyContains = companyContains
        self.networkContains = networkContains
        self.originalLanguage = originalLanguage
        self.country = country
        self.providerScore = providerScore
    }

    public init(json: JSONValue?) {
        self = Self.splitRules(json).filter
    }

    public static func normalizedList(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in values {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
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
        guard case let .clause(fieldRaw, opRaw, value) = BrowseFilterNode(json: clause),
              let field = BrowseFilterField(rawValue: fieldRaw),
              let op = BrowseFilterOperator(rawValue: opRaw),
              BrowseFilterNode.clause(field: fieldRaw, op: opRaw, value: value).validationIssue() == nil
        else { return false }
        switch (field, op, value) {
        case (.kind, .eq, let .text(text)) where kind == nil && kinds.isEmpty:
            kind = text
        case (.watched, .eq, let .bool(flag)) where watched == nil:
            watched = flag
        case (.addedWithinDays, .eq, let .number(days)) where addedWithinDays == nil && days > 0:
            addedWithinDays = days
        case (.rating, .gte, let .number(rating)) where minimumRating == nil && ratingMin == nil:
            minimumRating = rating
        case (.rating, .gte, let .float(rating)) where ratingMin == nil && minimumRating == nil:
            ratingMin = rating
        case (.rating, .lte, let .number(rating)) where ratingMax == nil:
            ratingMax = Double(rating)
        case (.rating, .lte, let .float(rating)) where ratingMax == nil:
            ratingMax = rating
        case (.year, .gte, let .number(year)) where minimumYear == nil && yearFrom == nil:
            minimumYear = year
        case (.year, .lte, let .number(year)) where yearTo == nil:
            yearTo = year
        case (.title, .contains, let .text(text)) where titleContains == nil:
            titleContains = text
        case (.kind, .inList, let .textList(values)) where kinds.isEmpty && kind == nil:
            kinds = Self.normalizedList(values)
        case (.genre, .inList, let .textList(values)) where genres.isEmpty:
            genres = Self.normalizedList(values)
        case (.contentRating, .inList, let .textList(values)) where contentRatings.isEmpty:
            contentRatings = Self.normalizedList(values)
        case (.library, .inList, let .textList(values)) where libraries.isEmpty:
            libraries = Self.normalizedList(values)
        case (.person, .inList, let .textList(values)) where people.isEmpty:
            people = Self.normalizedList(values)
        case (.marinerScore, .gte, let .number(score)) where marinerScoreMin == nil:
            marinerScoreMin = Double(score)
        case (.marinerScore, .gte, let .float(score)) where marinerScoreMin == nil:
            marinerScoreMin = score
        case (.marinerScore, .lte, let .number(score)) where marinerScoreMax == nil:
            marinerScoreMax = Double(score)
        case (.marinerScore, .lte, let .float(score)) where marinerScoreMax == nil:
            marinerScoreMax = score
        case (.runtime, .gte, let .number(minutes)) where runtimeMin == nil:
            runtimeMin = minutes
        case (.runtime, .lte, let .number(minutes)) where runtimeMax == nil:
            runtimeMax = minutes
        case (.releaseDate, .gte, let .number(seconds)) where releaseDateFrom == nil:
            releaseDateFrom = seconds
        case (.releaseDate, .lte, let .number(seconds)) where releaseDateTo == nil:
            releaseDateTo = seconds
        case (.unmatched, .eq, let .bool(flag)) where unmatched == nil:
            unmatched = flag
        case (.company, .contains, let .text(text)) where companyContains == nil:
            companyContains = text
        case (.network, .contains, let .text(text)) where networkContains == nil:
            networkContains = text
        case (.originalLanguage, .eq, let .text(text)) where originalLanguage == nil:
            originalLanguage = text
        case (.country, .eq, let .text(text)) where country == nil:
            country = text
        case (.providerScore, let op, let .providerScore(provider, metric, threshold))
            where providerScore == nil:
            providerScore = BrowseProviderScoreFilter(
                provider: provider,
                metric: metric,
                threshold: threshold,
                op: op
            )
        default:
            return false
        }
        return true
    }

    private static func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    public var node: BrowseFilterNode? {
        var clauses: [BrowseFilterNode] = []
        if let value = Self.trimmed(kind) {
            clauses.append(.clause(field: .kind, op: .eq, value: .text(value)))
        }
        if let watched {
            clauses.append(.clause(field: .watched, op: .eq, value: .bool(watched)))
        }
        if let addedWithinDays, addedWithinDays > 0 {
            clauses.append(.clause(field: .addedWithinDays, op: .eq, value: .number(addedWithinDays)))
        }
        if let minimumRating {
            clauses.append(.clause(field: .rating, op: .gte, value: .number(minimumRating)))
        }
        if let minimumYear {
            clauses.append(.clause(field: .year, op: .gte, value: .number(minimumYear)))
        }
        if let title = Self.trimmed(titleContains) {
            clauses.append(.clause(field: .title, op: .contains, value: .text(title)))
        }
        let lists: [(BrowseFilterField, [String])] = [
            (.kind, kinds),
            (.genre, genres),
            (.contentRating, contentRatings),
            (.library, libraries),
            (.person, people),
        ]
        for (field, values) in lists {
            let list = Self.normalizedList(values)
            if !list.isEmpty {
                clauses.append(.clause(field: field, op: .inList, value: .textList(list)))
            }
        }
        if let yearFrom {
            clauses.append(.clause(field: .year, op: .gte, value: .number(yearFrom)))
        }
        if let yearTo {
            clauses.append(.clause(field: .year, op: .lte, value: .number(yearTo)))
        }
        if let ratingMin, ratingMin.isFinite {
            clauses.append(.clause(field: .rating, op: .gte, value: .float(ratingMin)))
        }
        if let ratingMax, ratingMax.isFinite {
            clauses.append(.clause(field: .rating, op: .lte, value: .float(ratingMax)))
        }
        if let marinerScoreMin, marinerScoreMin.isFinite {
            clauses.append(.clause(field: .marinerScore, op: .gte, value: .float(marinerScoreMin)))
        }
        if let marinerScoreMax, marinerScoreMax.isFinite {
            clauses.append(.clause(field: .marinerScore, op: .lte, value: .float(marinerScoreMax)))
        }
        if let runtimeMin {
            clauses.append(.clause(field: .runtime, op: .gte, value: .number(runtimeMin)))
        }
        if let runtimeMax {
            clauses.append(.clause(field: .runtime, op: .lte, value: .number(runtimeMax)))
        }
        if let releaseDateFrom {
            clauses.append(.clause(field: .releaseDate, op: .gte, value: .number(releaseDateFrom)))
        }
        if let releaseDateTo {
            clauses.append(.clause(field: .releaseDate, op: .lte, value: .number(releaseDateTo)))
        }
        if let unmatched {
            clauses.append(.clause(field: .unmatched, op: .eq, value: .bool(unmatched)))
        }
        if let company = Self.trimmed(companyContains) {
            clauses.append(.clause(field: .company, op: .contains, value: .text(company)))
        }
        if let network = Self.trimmed(networkContains) {
            clauses.append(.clause(field: .network, op: .contains, value: .text(network)))
        }
        if let language = Self.trimmed(originalLanguage) {
            clauses.append(.clause(field: .originalLanguage, op: .eq, value: .text(language)))
        }
        if let country = Self.trimmed(country) {
            clauses.append(.clause(field: .country, op: .eq, value: .text(country)))
        }
        if let providerScore,
           let provider = Self.trimmed(providerScore.provider),
           let metric = Self.trimmed(providerScore.metric),
           providerScore.threshold.isFinite {
            clauses.append(.clause(
                field: .providerScore,
                op: providerScore.op,
                value: .providerScore(
                    provider: provider,
                    metric: metric,
                    threshold: providerScore.threshold
                )
            ))
        }
        switch clauses.count {
        case 0: return nil
        case 1: return clauses[0]
        default: return .group(conjunction: conjunction, children: clauses)
        }
    }

    public var isEmpty: Bool { node == nil }

    public var clauseCount: Int { node?.clauseCount ?? 0 }

    public var validationIssue: BrowseFilterValidationIssue? {
        node?.validationIssue()
    }

    /// Removes every clause matching one field and operator. Used by active
    /// filter chips so removal is deterministic and never drops another rule.
    public func removingClause(field: String, op: String) -> BrowseFilter {
        guard let field = BrowseFilterField(rawValue: field),
              let op = BrowseFilterOperator(rawValue: op) else { return self }
        var updated = self
        switch field {
        case .kind:
            if op == .eq { updated.kind = nil }
            if op == .inList { updated.kinds = [] }
        case .watched:
            updated.watched = nil
        case .addedWithinDays:
            updated.addedWithinDays = nil
        case .rating:
            if op == .gte {
                updated.minimumRating = nil
                updated.ratingMin = nil
            } else if op == .lte {
                updated.ratingMax = nil
            }
        case .year:
            if op == .gte {
                updated.minimumYear = nil
                updated.yearFrom = nil
            } else if op == .lte {
                updated.yearTo = nil
            }
        case .title:
            updated.titleContains = nil
        case .genre:
            updated.genres = []
        case .contentRating:
            updated.contentRatings = []
        case .library:
            updated.libraries = []
        case .person:
            updated.people = []
        case .marinerScore:
            if op == .gte { updated.marinerScoreMin = nil }
            if op == .lte { updated.marinerScoreMax = nil }
        case .runtime:
            if op == .gte { updated.runtimeMin = nil }
            if op == .lte { updated.runtimeMax = nil }
        case .releaseDate:
            if op == .gte { updated.releaseDateFrom = nil }
            if op == .lte { updated.releaseDateTo = nil }
        case .unmatched:
            updated.unmatched = nil
        case .company:
            updated.companyContains = nil
        case .network:
            updated.networkContains = nil
        case .originalLanguage:
            updated.originalLanguage = nil
        case .country:
            updated.country = nil
        case .providerScore:
            updated.providerScore = nil
        case .added:
            break
        }
        return updated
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
