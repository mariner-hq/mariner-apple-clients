import Foundation
import MarinerKit

/// One editable clause in the native macOS filter tree. Raw scalar text stays
/// exactly as typed so malformed values are validated and reported instead of
/// silently disappearing; only a validated draft compiles into a request.
struct MacBrowseFilterClauseDraft: Identifiable, Equatable, Sendable {
    let id: UUID
    var field: SmartPlaylistRuleField
    var op: SmartPlaylistFilterOperator
    var text: String
    var list: [String]
    var bool: Bool
    var provider: String
    var metric: String

    init(
        id: UUID = UUID(),
        field: SmartPlaylistRuleField = .title,
        op: SmartPlaylistFilterOperator? = nil,
        text: String = "",
        list: [String] = [],
        bool: Bool = false,
        provider: String = "tmdb",
        metric: String = BrowseScoreMetric.userRating.rawValue
    ) {
        self.id = id
        self.field = field
        self.op = op ?? Self.defaultOperator(for: field)
        self.text = text
        self.list = list
        self.bool = bool
        self.provider = provider
        self.metric = metric
    }

    static func defaultOperator(for field: SmartPlaylistRuleField) -> SmartPlaylistFilterOperator {
        field.spec.operators.first ?? .eq
    }

    static func supportedOperators(for field: SmartPlaylistRuleField) -> [SmartPlaylistFilterOperator] {
        let operators = field.spec.operators
        return operators.isEmpty ? [.eq] : operators
    }

    mutating func setField(_ newField: SmartPlaylistRuleField) {
        self = MacBrowseFilterClauseDraft(id: id, field: newField)
    }

    mutating func setOperator(_ newOperator: SmartPlaylistFilterOperator) {
        guard Self.supportedOperators(for: field).contains(newOperator) else { return }
        op = newOperator
    }

    mutating func toggleListValue(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let index = list.firstIndex(of: trimmed) {
            list.remove(at: index)
        } else {
            list = BrowseFilter.normalizedList(list + [trimmed])
        }
    }
}

struct MacBrowseFilterGroupDraft: Equatable, Sendable {
    let id: UUID
    var conjunction: SmartPlaylistConjunction
    var children: [MacBrowseFilterNodeDraft]

    init(
        id: UUID = UUID(),
        conjunction: SmartPlaylistConjunction = .and,
        children: [MacBrowseFilterNodeDraft] = []
    ) {
        self.id = id
        self.conjunction = conjunction
        self.children = children
    }
}

indirect enum MacBrowseFilterNodeDraft: Equatable, Sendable {
    case clause(MacBrowseFilterClauseDraft)
    case group(MacBrowseFilterGroupDraft)

    var id: UUID {
        switch self {
        case let .clause(clause): clause.id
        case let .group(group): group.id
        }
    }
}

struct MacBrowseFilterChip: Identifiable, Equatable, Sendable {
    let id: UUID
    let label: String
    let field: String
    let op: String
}

enum MacBrowseFilterRowKind: Equatable, Sendable {
    case group(group: MacBrowseFilterGroupDraft, depth: Int, isRoot: Bool, groupNumber: Int?)
    case clause(clause: MacBrowseFilterClauseDraft, depth: Int, ordinal: Int)
}

struct MacBrowseFilterRow: Identifiable, Equatable, Sendable {
    let id: UUID
    let kind: MacBrowseFilterRowKind
}

/// Pure recursive AND/OR filter editing state for all macOS browse surfaces.
/// Verified field vocabulary and operator matrices come from the shared
/// `SmartPlaylistRuleField` specs; compiled clauses use `BrowseFilterNode` so
/// validation and wire encoding stay identical to the Apple client.
struct MacBrowseFilterDraft: Equatable, Sendable {
    var root: MacBrowseFilterGroupDraft

    init() {
        root = MacBrowseFilterGroupDraft()
    }

    var isEmpty: Bool { root.children.isEmpty }
    var clauseCount: Int { root.clauseCount }
    var appliedCount: Int { validationIssue() == nil ? clauseCount : 0 }

    mutating func reset() {
        root = MacBrowseFilterGroupDraft()
    }

    // MARK: - Tree editing

    mutating func setConjunction(groupID: UUID, conjunction: SmartPlaylistConjunction) {
        MacBrowseFilterTree.mutateGroup(groupID: groupID, in: &root) { group in
            group.conjunction = conjunction
        }
    }

    @discardableResult
    mutating func addClause(toGroup groupID: UUID, field: SmartPlaylistRuleField = .title) -> UUID? {
        var created: MacBrowseFilterClauseDraft?
        MacBrowseFilterTree.mutateGroup(groupID: groupID, in: &root) { group in
            let clause = MacBrowseFilterClauseDraft(field: field)
            created = clause
            group.children.append(.clause(clause))
        }
        return created?.id
    }

    @discardableResult
    mutating func addGroup(toGroup groupID: UUID, field: SmartPlaylistRuleField = .title) -> UUID? {
        guard let depth = MacBrowseFilterTree.depth(ofGroup: groupID, in: root),
              depth < SmartPlaylistDraft.maximumGroupDepth
        else { return nil }
        let nested = MacBrowseFilterGroupDraft(
            conjunction: .and,
            children: [.clause(MacBrowseFilterClauseDraft(field: field))]
        )
        var added = false
        MacBrowseFilterTree.mutateGroup(groupID: groupID, in: &root) { group in
            group.children.append(.group(nested))
            added = true
        }
        return added ? nested.id : nil
    }

    @discardableResult
    mutating func removeNode(id: UUID) -> Bool {
        guard id != root.id else { return false }
        let removed = MacBrowseFilterTree.remove(id: id, from: &root)
        if removed {
            MacBrowseFilterTree.pruneEmptyNestedGroups(&root)
        }
        return removed
    }

    mutating func removeAllClauses(field: SmartPlaylistRuleField) {
        MacBrowseFilterTree.removeField(field, from: &root)
        MacBrowseFilterTree.pruneEmptyNestedGroups(&root)
    }

    mutating func setField(clauseID: UUID, field: SmartPlaylistRuleField) {
        updateClause(id: clauseID) { clause in
            clause.setField(field)
        }
    }

    mutating func setOperator(clauseID: UUID, op: SmartPlaylistFilterOperator) {
        updateClause(id: clauseID) { clause in
            clause.setOperator(op)
        }
    }

    mutating func toggleListValue(clauseID: UUID, value: String) {
        updateClause(id: clauseID) { clause in
            clause.toggleListValue(value)
        }
    }

    mutating func updateClause(id: UUID, transform: (inout MacBrowseFilterClauseDraft) -> Void) {
        MacBrowseFilterTree.mutateClause(clauseID: id, in: &root, transform: transform)
    }

    func clause(id: UUID) -> MacBrowseFilterClauseDraft? {
        MacBrowseFilterTree.findClause(id: id, in: root)
    }

    func group(id: UUID) -> MacBrowseFilterGroupDraft? {
        MacBrowseFilterTree.findGroup(id: id, in: root)
    }

    func ordinal(ofClause id: UUID) -> Int? {
        MacBrowseFilterTree.ordinal(ofClause: id, in: root)
    }

    // MARK: - Validation and compilation

    func validationIssue() -> BrowseFilterValidationIssue? {
        if root.children.isEmpty { return nil }
        return Self.groupValidationIssue(root, depth: 0, isRoot: true)
    }

    /// The validated request tree, or nil while empty or invalid.
    var appliedNode: BrowseFilterNode? {
        guard validationIssue() == nil, !root.children.isEmpty else { return nil }
        return Self.compileRoot(root)
    }

    /// The exact tree sent by `BrowseStore`: an immutable pinned base filter
    /// wraps a non-empty viewer tree in one outer AND, while non-pinned
    /// surfaces keep the compiled viewer tree (including singleton root
    /// flattening) without an extra wrapper level.
    func composedNode(with baseFilter: BrowseFilterNode?) -> BrowseFilterNode? {
        guard let viewer = appliedNode else { return baseFilter }
        guard let baseFilter else { return viewer }
        return .group(
            conjunction: BrowseFilterConjunction.and.rawValue,
            children: [baseFilter, viewer]
        )
    }

    /// Validates the final composed tree, not just the editable draft. This
    /// catches a multi-child root that passes draft depth checks but exceeds
    /// `BrowseFilterLimits.maxDepth` once a pinned base filter wraps it.
    func validationIssue(including baseFilter: BrowseFilterNode?) -> BrowseFilterValidationIssue? {
        if let issue = validationIssue() { return issue }
        return composedNode(with: baseFilter)?.validationIssue()
    }

    private static func clauseValidationIssue(
        _ clause: MacBrowseFilterClauseDraft
    ) -> BrowseFilterValidationIssue? {
        let allowed = MacBrowseFilterClauseDraft.supportedOperators(for: clause.field)
        guard allowed.contains(clause.op) else {
            return .unsupportedOperator(field: clause.field.rawValue, operator: clause.op.rawValue)
        }
        let fieldToken = clause.field.rawValue
        let raw = clause.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch clause.field.spec.control {
        case .text:
            guard !raw.isEmpty else { return .emptyValue(field: fieldToken) }
        case .bool:
            break
        case .list, .person:
            guard !clause.list.isEmpty else { return .emptyValue(field: fieldToken) }
            if clause.list.count > BrowseFilterLimits.maxListValues {
                return .listTooLong(field: fieldToken)
            }
            if clause.list.contains(where: {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                return .emptyValue(field: fieldToken)
            }
        case .number:
            guard !raw.isEmpty else { return .emptyValue(field: fieldToken) }
            guard let number = Double(raw), number.isFinite else {
                return .notANumber(field: fieldToken)
            }
            guard let whole = Int(exactly: number) else {
                return .notAWholeNumber(field: fieldToken)
            }
            if clause.field == .addedWithinDays, whole <= 0 {
                return .outOfRange(field: fieldToken)
            }
            if (clause.field == .runtime || clause.field == .releaseDate), whole < 0 {
                return .outOfRange(field: fieldToken)
            }
            if clause.field == .marinerScore, !(0...100).contains(whole) {
                return .outOfRange(field: fieldToken)
            }
        case .float:
            guard !raw.isEmpty else { return .emptyValue(field: fieldToken) }
            guard let number = Double(raw), number.isFinite else {
                return .notANumber(field: fieldToken)
            }
            if clause.field == .marinerScore, !(0.0...100.0).contains(number) {
                return .outOfRange(field: fieldToken)
            }
        case .providerScore:
            guard !clause.provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  BrowseScoreMetric(rawValue: clause.metric) != nil
            else { return .invalidProviderScore }
            guard !raw.isEmpty else { return .emptyValue(field: fieldToken) }
            guard let number = Double(raw), number.isFinite else {
                return .notANumber(field: fieldToken)
            }
            guard (0.0...100.0).contains(number) else {
                return .outOfRange(field: fieldToken)
            }
        }
        return compileClauseNode(clause)?.validationIssue()
    }

    private static func groupValidationIssue(
        _ group: MacBrowseFilterGroupDraft,
        depth: Int,
        isRoot: Bool
    ) -> BrowseFilterValidationIssue? {
        if depth > BrowseFilterLimits.maxDepth { return .groupTooDeep }
        if group.children.isEmpty {
            return isRoot ? nil : .emptyGroup
        }
        if group.children.count > BrowseFilterLimits.maxChildren { return .groupTooWide }
        for node in group.children {
            if depth + 1 > BrowseFilterLimits.maxDepth { return .groupTooDeep }
            switch node {
            case let .clause(clause):
                if let issue = clauseValidationIssue(clause) { return issue }
            case let .group(nested):
                if let issue = groupValidationIssue(nested, depth: depth + 1, isRoot: false) {
                    return issue
                }
            }
        }
        return nil
    }

    private static func compiledValue(_ clause: MacBrowseFilterClauseDraft) -> BrowseFilterValue? {
        func trimmedText() -> String {
            clause.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        switch clause.field.spec.valueKind {
        case .text:
            return .text(trimmedText())
        case .number:
            guard let number = Double(trimmedText()),
                  number.isFinite,
                  let whole = Int(exactly: number) else { return nil }
            return .number(whole)
        case .float:
            guard let number = Double(trimmedText()), number.isFinite else { return nil }
            return .float(number)
        case .bool:
            return .bool(clause.bool)
        case .textList:
            return .textList(BrowseFilter.normalizedList(clause.list))
        case .providerScore:
            guard let threshold = Double(trimmedText()), threshold.isFinite else { return nil }
            return .providerScore(
                provider: clause.provider.trimmingCharacters(in: .whitespacesAndNewlines),
                metric: clause.metric,
                threshold: threshold
            )
        }
    }

    private static func compileClauseNode(
        _ clause: MacBrowseFilterClauseDraft
    ) -> BrowseFilterNode? {
        guard let value = compiledValue(clause) else { return nil }
        return .clause(field: clause.field.rawValue, op: clause.op.rawValue, value: value)
    }

    private static func compileGroup(_ group: MacBrowseFilterGroupDraft) -> BrowseFilterNode? {
        let children = group.children.compactMap { node -> BrowseFilterNode? in
            switch node {
            case let .clause(clause):
                return compileClauseNode(clause)
            case let .group(nested):
                return compileGroup(nested)
            }
        }
        guard !children.isEmpty else { return nil }
        return .group(conjunction: group.conjunction.rawValue, children: children)
    }

    private static func compileRoot(_ root: MacBrowseFilterGroupDraft) -> BrowseFilterNode? {
        let children = root.children.compactMap { node -> BrowseFilterNode? in
            switch node {
            case let .clause(clause):
                return compileClauseNode(clause)
            case let .group(nested):
                return compileGroup(nested)
            }
        }
        switch children.count {
        case 0:
            return nil
        case 1:
            return children[0]
        default:
            return .group(conjunction: root.conjunction.rawValue, children: children)
        }
    }

    // MARK: - Active chips and lookup ids

    func personIDs() -> [String] {
        lookupIDs(for: .person)
    }

    func genreIDs() -> [String] {
        lookupIDs(for: .genre)
    }

    func libraryIDs() -> [String] {
        lookupIDs(for: .library)
    }

    private func lookupIDs(for field: SmartPlaylistRuleField) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        MacBrowseFilterTree.forEachClause(in: root) { clause in
            guard clause.field == field else { return }
            for raw in clause.list {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty, seen.insert(value).inserted else { continue }
                result.append(value)
            }
        }
        return result
    }

    func chips(
        strings: AppStrings,
        lookups: SmartPlaylistLookupNames = SmartPlaylistLookupNames(),
        hidesKind: Bool = false
    ) -> [MacBrowseFilterChip] {
        var items: [MacBrowseFilterChip] = []
        MacBrowseFilterTree.forEachClause(in: root) { clause in
            if hidesKind, clause.field == .kind { return }
            guard let node = Self.compileClauseNode(clause),
                  let json = node.jsonValue else { return }
            let label = SmartPlaylistRuleSummary.summary(
                rules: json,
                strings: strings,
                lookups: lookups
            )
            items.append(MacBrowseFilterChip(
                id: clause.id,
                label: label.trimmingCharacters(in: .whitespacesAndNewlines),
                field: clause.field.rawValue,
                op: clause.op.rawValue
            ))
        }
        return items
    }

    func displayRows() -> [MacBrowseFilterRow] {
        MacBrowseFilterTree.displayRows(in: root)
    }
}
