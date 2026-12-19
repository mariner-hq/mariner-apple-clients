import Foundation

/// A boolean combination used by smart-playlist rule groups.
public enum SmartPlaylistConjunction: String, Sendable, Hashable, CaseIterable, Identifiable {
    case and
    case or

    public var id: String { rawValue }
}

/// Operators accepted by the server's filter compiler. The raw values are the
/// wire tokens stored inside a smart playlist's `rules` tree.
public enum SmartPlaylistFilterOperator: String, Sendable, Hashable, CaseIterable, Identifiable {
    case contains
    case eq
    case notEq = "not_eq"
    case gt
    case gte
    case lt
    case lte
    case inList = "in"
    case notInList = "not_in"

    public var id: String { rawValue }
}

/// Every field the server's filter compiler accepts.
public enum SmartPlaylistRuleField: String, Sendable, Hashable, CaseIterable, Identifiable {
    case title
    case kind
    case genre
    case year
    case rating
    case marinerScore = "mariner_score"
    case runtime
    case added
    case releaseDate = "release_date"
    case addedWithinDays = "added_within_days"
    case contentRating = "content_rating"
    case library
    case person
    case company
    case network
    case originalLanguage = "original_language"
    case country
    case providerScore = "provider_score"
    case watched
    case unmatched

    public var id: String { rawValue }
}

public enum SmartPlaylistValueKind: Sendable, Hashable {
    case text
    case number
    case float
    case bool
    case textList
    case providerScore
}

public enum SmartPlaylistFieldControl: Sendable, Hashable {
    case text
    case number
    case float
    case bool
    case list
    case person
    case providerScore
}

/// Verified field vocabulary: the operators the server validates for the
/// field and the value control the editor renders.
public struct SmartPlaylistFieldSpec: Sendable, Hashable {
    public let field: SmartPlaylistRuleField
    /// Empty means a fixed equality comparison with no operator control.
    public let operators: [SmartPlaylistFilterOperator]
    public let control: SmartPlaylistFieldControl
    public let valueKind: SmartPlaylistValueKind

    public init(
        field: SmartPlaylistRuleField,
        operators: [SmartPlaylistFilterOperator],
        control: SmartPlaylistFieldControl,
        valueKind: SmartPlaylistValueKind
    ) {
        self.field = field
        self.operators = operators
        self.control = control
        self.valueKind = valueKind
    }
}

public extension SmartPlaylistRuleField {
    var spec: SmartPlaylistFieldSpec {
        switch self {
        case .title:
            return .init(field: self, operators: [.contains], control: .text, valueKind: .text)
        case .kind, .genre, .contentRating, .library:
            return .init(field: self, operators: [.inList, .notInList], control: .list, valueKind: .textList)
        case .person:
            return .init(field: self, operators: [.inList, .notInList], control: .person, valueKind: .textList)
        case .year, .runtime, .added, .releaseDate:
            return .init(field: self, operators: [.gte, .lte], control: .number, valueKind: .number)
        case .rating, .marinerScore:
            return .init(field: self, operators: [.gte, .lte], control: .float, valueKind: .float)
        case .addedWithinDays:
            return .init(field: self, operators: [], control: .number, valueKind: .number)
        case .company, .network:
            return .init(field: self, operators: [.contains], control: .text, valueKind: .text)
        case .originalLanguage, .country:
            return .init(field: self, operators: [.eq], control: .text, valueKind: .text)
        case .providerScore:
            return .init(field: self, operators: [.gte, .lte], control: .providerScore, valueKind: .providerScore)
        case .watched, .unmatched:
            return .init(field: self, operators: [], control: .bool, valueKind: .bool)
        }
    }

    /// The operator a freshly created clause starts with.
    var defaultOperator: SmartPlaylistFilterOperator {
        spec.operators.first ?? .eq
    }

    func defaultValue(for filterOperator: SmartPlaylistFilterOperator) -> SmartPlaylistRuleValue {
        switch spec.control {
        case .text:
            return .text("")
        case .number:
            return .empty(.number)
        case .float:
            return .empty(.float)
        case .bool:
            return .bool(false)
        case .list, .person:
            if spec.operators.contains(filterOperator) || filterOperator == .inList || filterOperator == .notInList {
                return .textList([])
            }
            return .text("")
        case .providerScore:
            return .providerScore(
                SmartPlaylistProviderScore(provider: "tmdb", metric: "user_rating", threshold: nil)
            )
        }
    }

    func makeClause() -> SmartPlaylistRuleClause {
        let operation = defaultOperator
        return SmartPlaylistRuleClause(
            field: self,
            filterOperator: operation,
            value: defaultValue(for: operation)
        )
    }
}

public struct SmartPlaylistProviderScore: Sendable, Hashable {
    public var provider: String
    public var metric: String
    /// Normalized 0...100 threshold. `nil` while the value has not been typed.
    public var threshold: Double?

    public init(provider: String, metric: String, threshold: Double?) {
        self.provider = provider
        self.metric = metric
        self.threshold = threshold
    }
}

public enum SmartPlaylistRuleValue: Sendable, Hashable {
    case empty(SmartPlaylistValueKind)
    case text(String)
    case number(Int)
    case float(Double)
    case bool(Bool)
    case textList([String])
    case providerScore(SmartPlaylistProviderScore)

    public var isEmpty: Bool {
        if case .empty = self { return true }
        return false
    }

    public var jsonValue: JSONValue? {
        switch self {
        case .empty:
            return nil
        case let .text(value):
            return .object(["type": .string("text"), "value": .string(value)])
        case let .number(value):
            return .object(["type": .string("number"), "value": .number(Double(value))])
        case let .float(value):
            guard value.isFinite else { return nil }
            return .object(["type": .string("float"), "value": .number(value)])
        case let .bool(value):
            return .object(["type": .string("bool"), "value": .bool(value)])
        case let .textList(values):
            return .object([
                "type": .string("text_list"),
                "value": .array(values.map { .string($0) }),
            ])
        case let .providerScore(score):
            guard let threshold = score.threshold, threshold.isFinite else { return nil }
            return .object([
                "type": .string("provider_score"),
                "value": .object([
                    "provider": .string(score.provider),
                    "metric": .string(score.metric),
                    "threshold": .number(threshold),
                ]),
            ])
        }
    }

    public init?(json: JSONValue) {
        guard case let .object(object) = json,
              let type = object["type"]?.stringValue,
              let value = object["value"] else { return nil }
        switch type {
        case "text":
            guard let text = value.stringValue else { return nil }
            self = .text(text)
        case "number":
            guard let number = value.doubleValue, let exact = Int(exactly: number) else { return nil }
            self = .number(exact)
        case "float":
            guard let number = value.doubleValue, number.isFinite else { return nil }
            self = .float(number)
        case "bool":
            guard let flag = value.boolValue else { return nil }
            self = .bool(flag)
        case "text_list":
            guard let list = value.arrayValue else { return nil }
            var strings: [String] = []
            for entry in list {
                guard let string = entry.stringValue else { return nil }
                strings.append(string)
            }
            self = .textList(strings)
        case "provider_score":
            guard case let .object(score) = value,
                  let provider = score["provider"]?.stringValue,
                  let metric = score["metric"]?.stringValue,
                  let threshold = score["threshold"]?.doubleValue else { return nil }
            self = .providerScore(
                SmartPlaylistProviderScore(
                    provider: provider,
                    metric: metric,
                    threshold: threshold.isFinite ? threshold : nil
                )
            )
        default:
            return nil
        }
    }
}

public struct SmartPlaylistRuleClause: Sendable, Hashable {
    public var field: SmartPlaylistRuleField
    public var filterOperator: SmartPlaylistFilterOperator
    public var value: SmartPlaylistRuleValue

    public init(
        field: SmartPlaylistRuleField,
        filterOperator: SmartPlaylistFilterOperator,
        value: SmartPlaylistRuleValue
    ) {
        self.field = field
        self.filterOperator = filterOperator
        self.value = value
    }

    public var isComplete: Bool {
        switch value {
        case let .text(text):
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .bool:
            return true
        case let .number(number):
            switch field {
            case .addedWithinDays:
                return number > 0
            case .marinerScore:
                return (0...100).contains(number)
            default:
                return true
            }
        case let .float(number):
            guard number.isFinite else { return false }
            if field == .marinerScore {
                return (0.0...100.0).contains(number)
            }
            return true
        case let .textList(values):
            return !values.isEmpty
        case let .providerScore(score):
            guard !score.provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !score.metric.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let threshold = score.threshold,
                  threshold.isFinite else { return false }
            return (0.0...100.0).contains(threshold)
        case .empty:
            return false
        }
    }

    public var jsonValue: JSONValue? {
        guard isComplete, let encodedValue = value.jsonValue else { return nil }
        return .object([
            "kind": .string("clause"),
            "field": .string(field.rawValue),
            "operator": .string(filterOperator.rawValue),
            "value": encodedValue,
        ])
    }

    public static func parse(_ json: JSONValue) -> SmartPlaylistRuleClause? {
        guard case let .object(object) = json,
              object["kind"]?.stringValue == "clause",
              let fieldRaw = object["field"]?.stringValue,
              let field = SmartPlaylistRuleField(rawValue: fieldRaw),
              let operatorRaw = object["operator"]?.stringValue,
              let filterOperator = SmartPlaylistFilterOperator(rawValue: operatorRaw),
              let valueJSON = object["value"],
              let value = SmartPlaylistRuleValue(json: valueJSON) else { return nil }
        return SmartPlaylistRuleClause(field: field, filterOperator: filterOperator, value: value)
    }
}

public struct SmartPlaylistRuleNode: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case clause(SmartPlaylistRuleClause)
        case group(SmartPlaylistRuleGroup)
        /// A rule shape this client does not model; preserved verbatim on save.
        case opaque(JSONValue)
    }

    public let id: UUID
    public var kind: Kind

    public init(id: UUID = UUID(), kind: Kind) {
        self.id = id
        self.kind = kind
    }
}

public struct SmartPlaylistRuleGroup: Sendable, Hashable {
    public let id: UUID
    public var conjunction: SmartPlaylistConjunction
    public var children: [SmartPlaylistRuleNode]

    public init(
        id: UUID = UUID(),
        conjunction: SmartPlaylistConjunction = .and,
        children: [SmartPlaylistRuleNode] = []
    ) {
        self.id = id
        self.conjunction = conjunction
        self.children = children
    }
}

/// Multi-key sort field vocabulary accepted by the server's `parse_sort_key`.
public enum SmartPlaylistSortField: String, Sendable, Hashable, CaseIterable, Identifiable {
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

    static func parse(_ raw: String) -> SmartPlaylistSortField? {
        switch raw {
        case "title": return .title
        case "added": return .added
        case "updated": return .updated
        case "year": return .year
        case "release_date", "release": return .releaseDate
        case "rating": return .rating
        case "popularity", "mariner_popularity": return .popularity
        case "mariner_score", "score", "mariner": return .marinerScore
        case "runtime": return .runtime
        case "size": return .size
        case "episode_count", "episodes": return .episodeCount
        case "season_count", "seasons": return .seasonCount
        case "next_air_date", "next_air": return .nextAirDate
        default: return nil
        }
    }
}

public enum SmartPlaylistSortDirection: String, Sendable, Hashable, CaseIterable, Identifiable {
    case asc
    case desc

    public var id: String { rawValue }

    public var flipped: SmartPlaylistSortDirection {
        self == .asc ? .desc : .asc
    }
}

/// One sort level. A token this client does not recognize stays as an opaque
/// row and is written back unchanged in its original position.
public struct SmartPlaylistSortRow: Identifiable, Sendable, Hashable {
    public let id: UUID
    public var field: SmartPlaylistSortField?
    public var direction: SmartPlaylistSortDirection
    public var originalToken: String?

    public init(
        id: UUID = UUID(),
        field: SmartPlaylistSortField?,
        direction: SmartPlaylistSortDirection = .asc,
        originalToken: String? = nil
    ) {
        self.id = id
        self.field = field
        self.direction = direction
        self.originalToken = originalToken
    }

    public var token: String {
        if let originalToken { return originalToken }
        guard let field else { return "" }
        return "\(field.rawValue)_\(direction.rawValue)"
    }

    public var isUnfamiliar: Bool { field == nil }

    public static func parse(_ token: String) -> SmartPlaylistSortRow? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let separator = trimmed.lastIndex(of: "_"), separator > trimmed.startIndex else {
            return SmartPlaylistSortRow(field: nil, originalToken: trimmed)
        }
        let fieldRaw = String(trimmed[..<separator])
        let directionRaw = String(trimmed[trimmed.index(after: separator)...])
        guard let field = SmartPlaylistSortField.parse(fieldRaw),
              let direction = SmartPlaylistSortDirection(rawValue: directionRaw) else {
            return SmartPlaylistSortRow(field: nil, originalToken: trimmed)
        }
        return SmartPlaylistSortRow(
            field: field,
            direction: direction,
            originalToken: trimmed
        )
    }
}

/// Complete editable smart-playlist definition. The rule tree is recursive
/// (arbitrary AND/OR nesting); clauses with no usable value are dropped when
/// compiling, and unfamiliar stored nodes and sort tokens survive editing.
public struct SmartPlaylistDraft: Sendable {
    private let originalRules: JSONValue?
    private let initialCompiledRules: JSONValue?
    public var root: SmartPlaylistRuleNode
    public var sortRows: [SmartPlaylistSortRow]

    public static let maximumFilterDepth = 8
    /// Deepest group nesting: the root group is depth zero and a clause inside
    /// the innermost group lands one level below it, so the server's depth
    /// limit is satisfied exactly at eight nested groups.
    public static let maximumGroupDepth = maximumFilterDepth - 1

    public init(_ playlist: SmartPlaylist?) {
        originalRules = playlist?.rules
        var parsedRoot = Self.parseRoot(playlist?.rules)
        let compiled = Self.compile(&parsedRoot)
        root = parsedRoot
        initialCompiledRules = compiled
        sortRows = (playlist?.sorts ?? []).compactMap(SmartPlaylistSortRow.parse)
    }

    /// The compiled server `FilterNode`, or JSON null when nothing is set.
    public var rules: JSONValue {
        if compiledRules == initialCompiledRules {
            return originalRules ?? .null
        }
        return compiledRules ?? .null
    }

    /// Filter value for the live match preview; nil omits the filter entirely.
    public var previewRules: JSONValue? {
        compiledRules
    }

    public var compiledRules: JSONValue? {
        var copy = root
        return Self.compile(&copy)
    }

    public var sorts: [String] {
        sortRows.map(\.token).filter { !$0.isEmpty }
    }

    /// Compatibility summary of the simple top-level chip clauses.
    public var filter: BrowseFilter {
        BrowseFilter(json: rules)
    }

    // MARK: - Rule tree editing

    public var rootGroupID: UUID { root.id }

    public var canAddRootGroup: Bool {
        Self.depth(ofGroup: root.id, in: root) ?? 0 < Self.maximumGroupDepth
    }

    public mutating func addClause(
        toGroup groupID: UUID,
        field: SmartPlaylistRuleField = .genre
    ) {
        Self.mutateGroup(groupID, in: &root) { group in
            group.children.append(
                SmartPlaylistRuleNode(kind: .clause(field.makeClause()))
            )
        }
    }

    @discardableResult
    public mutating func addGroup(toGroup groupID: UUID) -> Bool {
        guard let depth = Self.depth(ofGroup: groupID, in: root),
              depth < Self.maximumGroupDepth else { return false }
        var added = false
        Self.mutateGroup(groupID, in: &root) { group in
            let clause = SmartPlaylistRuleNode(kind: .clause(SmartPlaylistRuleField.genre.makeClause()))
            let nested = SmartPlaylistRuleNode(
                kind: .group(SmartPlaylistRuleGroup(conjunction: .and, children: [clause]))
            )
            group.children.append(nested)
            added = true
        }
        return added
    }

    public mutating func setConjunction(groupID: UUID, conjunction: SmartPlaylistConjunction) {
        Self.mutateGroup(groupID, in: &root) { group in
            group.conjunction = conjunction
        }
    }

    public mutating func updateClause(id: UUID, clause: SmartPlaylistRuleClause) {
        Self.replaceClause(id: id, clause: clause, in: &root)
    }

    public mutating func removeNode(id: UUID) {
        guard id != root.id else { return }
        Self.remove(id: id, from: &root)
    }

    // MARK: - Multi-key sort editing

    public mutating func addSort(
        field: SmartPlaylistSortField = .title,
        direction: SmartPlaylistSortDirection = .desc
    ) {
        sortRows.append(SmartPlaylistSortRow(field: field, direction: direction))
    }

    public mutating func updateSortField(id: UUID, field: SmartPlaylistSortField) {
        guard let index = sortRows.firstIndex(where: { $0.id == id }),
              !sortRows[index].isUnfamiliar else { return }
        sortRows[index].field = field
        sortRows[index].originalToken = nil
    }

    public mutating func toggleSortDirection(id: UUID) {
        guard let index = sortRows.firstIndex(where: { $0.id == id }),
              !sortRows[index].isUnfamiliar else { return }
        sortRows[index].direction = sortRows[index].direction.flipped
        sortRows[index].originalToken = nil
    }

    public mutating func removeSort(id: UUID) {
        sortRows.removeAll { $0.id == id }
    }

    // MARK: - Parsing and compilation

    private static func parseRoot(_ rules: JSONValue?) -> SmartPlaylistRuleNode {
        guard let rules, rules != .null else {
            return SmartPlaylistRuleNode(
                kind: .group(
                    SmartPlaylistRuleGroup(
                        conjunction: .and,
                        children: [
                            SmartPlaylistRuleNode(
                                kind: .group(
                                    SmartPlaylistRuleGroup(
                                        conjunction: .and,
                                        children: [
                                            SmartPlaylistRuleNode(
                                                kind: .clause(SmartPlaylistRuleField.genre.makeClause())
                                            ),
                                        ]
                                    )
                                )
                            ),
                        ]
                    )
                )
            )
        }
        if let group = parseGroup(rules) {
            return SmartPlaylistRuleNode(kind: .group(group))
        }
        if let clause = SmartPlaylistRuleClause.parse(rules) {
            return SmartPlaylistRuleNode(
                kind: .group(
                    SmartPlaylistRuleGroup(
                        conjunction: .and,
                        children: [SmartPlaylistRuleNode(kind: .clause(clause))]
                    )
                )
            )
        }
        return SmartPlaylistRuleNode(
            kind: .group(
                SmartPlaylistRuleGroup(
                    conjunction: .and,
                    children: [SmartPlaylistRuleNode(kind: .opaque(rules))]
                )
            )
        )
    }

    private static func parseGroup(_ json: JSONValue) -> SmartPlaylistRuleGroup? {
        guard case let .object(object) = json,
              object["kind"]?.stringValue == "group",
              let conjunctionRaw = object["conjunction"]?.stringValue,
              let conjunction = SmartPlaylistConjunction(rawValue: conjunctionRaw),
              case let .array(children)? = object["children"] else { return nil }
        return SmartPlaylistRuleGroup(
            conjunction: conjunction,
            children: children.map(parseNode)
        )
    }

    private static func parseNode(_ json: JSONValue) -> SmartPlaylistRuleNode {
        guard case let .object(object) = json,
              let kind = object["kind"]?.stringValue else {
            return SmartPlaylistRuleNode(kind: .opaque(json))
        }
        if kind == "clause", let clause = SmartPlaylistRuleClause.parse(json) {
            return SmartPlaylistRuleNode(kind: .clause(clause))
        }
        if kind == "group", let group = parseGroup(json) {
            return SmartPlaylistRuleNode(kind: .group(group))
        }
        return SmartPlaylistRuleNode(kind: .opaque(json))
    }

    private static func compile(_ node: inout SmartPlaylistRuleNode) -> JSONValue? {
        switch node.kind {
        case .opaque(let json):
            return json
        case .clause(let clause):
            return clause.jsonValue
        case var .group(group):
            var children: [JSONValue] = []
            for index in group.children.indices {
                if let compiled = compile(&group.children[index]) {
                    children.append(compiled)
                }
            }
            node.kind = .group(group)
            guard !children.isEmpty else { return nil }
            return .object([
                "kind": .string("group"),
                "conjunction": .string(group.conjunction.rawValue),
                "children": .array(children),
            ])
        }
    }

    // MARK: - Tree helpers

    private static func mutateGroup(
        _ groupID: UUID,
        in node: inout SmartPlaylistRuleNode,
        body: (inout SmartPlaylistRuleGroup) -> Void
    ) {
        guard case var .group(group) = node.kind else { return }
        if group.id == groupID {
            body(&group)
            node.kind = .group(group)
            return
        }
        for index in group.children.indices {
            mutateGroup(groupID, in: &group.children[index], body: body)
        }
        node.kind = .group(group)
    }

    private static func replaceClause(
        id: UUID,
        clause: SmartPlaylistRuleClause,
        in node: inout SmartPlaylistRuleNode
    ) {
        if node.id == id, case .clause = node.kind {
            node.kind = .clause(clause)
            return
        }
        guard case var .group(group) = node.kind else { return }
        for index in group.children.indices {
            replaceClause(id: id, clause: clause, in: &group.children[index])
        }
        node.kind = .group(group)
    }

    private static func remove(id: UUID, from node: inout SmartPlaylistRuleNode) {
        guard case var .group(group) = node.kind else { return }
        // Group editors identify a nested group by its group id, while clause
        // and opaque editors identify nodes by the node id.
        group.children.removeAll { child in
            if case let .group(nested) = child.kind, nested.id == id { return true }
            return child.id == id
        }
        for index in group.children.indices {
            remove(id: id, from: &group.children[index])
        }
        node.kind = .group(group)
    }

    private static func depth(ofGroup groupID: UUID, in node: SmartPlaylistRuleNode) -> Int? {
        guard case let .group(group) = node.kind else { return nil }
        if group.id == groupID { return 0 }
        for child in group.children {
            if let childDepth = depth(ofGroup: groupID, in: child) {
                return childDepth + 1
            }
        }
        return nil
    }
}
