import Foundation

extension BrowseFilterNode {
    /// Validates the clause matrix, value types, bounds and group limits that
    /// the server's query compiler enforces.
    public func validationIssue() -> BrowseFilterValidationIssue? {
        validate(depth: 0)
    }

    private func validate(depth: Int) -> BrowseFilterValidationIssue? {
        if depth > BrowseFilterLimits.maxDepth { return .groupTooDeep }
        switch self {
        case let .clause(field, op, value):
            return Self.validateClause(field: field, op: op, value: value)
        case let .group(conjunction, children):
            guard BrowseFilterConjunction(rawValue: conjunction) != nil else {
                return .unknownConjunction(conjunction)
            }
            if children.isEmpty { return .emptyGroup }
            if children.count > BrowseFilterLimits.maxChildren { return .groupTooWide }
            for child in children {
                if let issue = child.validate(depth: depth + 1) { return issue }
            }
            return nil
        }
    }

    private static func validateClause(
        field: String,
        op: String,
        value: BrowseFilterValue
    ) -> BrowseFilterValidationIssue? {
        guard let fieldValue = BrowseFilterField(rawValue: field) else {
            return .unknownField(field)
        }
        guard let operatorValue = BrowseFilterOperator(rawValue: op) else {
            return .unknownOperator(op)
        }
        let comparison: [BrowseFilterOperator] = [.gt, .gte, .lt, .lte]
        let membership: [BrowseFilterOperator] = [.inList, .notIn]
        let equalityOrMembership: [BrowseFilterOperator] = [.eq, .notEq, .inList, .notIn]

        func unsupported() -> BrowseFilterValidationIssue {
            .unsupportedOperator(field: field, operator: op)
        }
        func text(_ trimmed: Bool = true) -> BrowseFilterValidationIssue? {
            guard case let .text(raw) = value else { return .invalidValue(field: field) }
            let candidate = trimmed ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : raw
            return candidate.isEmpty ? .emptyValue(field: field) : nil
        }
        func list() -> BrowseFilterValidationIssue? {
            guard case let .textList(values) = value else { return .invalidValue(field: field) }
            if values.isEmpty { return .emptyValue(field: field) }
            if values.count > BrowseFilterLimits.maxListValues { return .listTooLong(field: field) }
            if values.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return .emptyValue(field: field)
            }
            return nil
        }
        func textOrList() -> BrowseFilterValidationIssue? {
            guard equalityOrMembership.contains(operatorValue) else { return unsupported() }
            return membership.contains(operatorValue) ? list() : text()
        }
        func wholeNumberCheck() -> BrowseFilterValidationIssue? {
            guard comparison.contains(operatorValue) else { return unsupported() }
            guard case .number = value else { return .invalidValue(field: field) }
            return nil
        }

        switch fieldValue {
        case .title:
            guard operatorValue == .contains else { return unsupported() }
            return text()
        case .kind, .library, .contentRating:
            return textOrList()
        case .genre, .person:
            guard membership.contains(operatorValue) else { return unsupported() }
            return list()
        case .year, .runtime, .added, .releaseDate:
            return wholeNumberCheck()
        case .rating:
            guard comparison.contains(operatorValue) else { return unsupported() }
            switch value {
            case .number: return nil
            case let .float(amount): return amount.isFinite ? nil : .nonFiniteNumber(field: field)
            default: return .invalidValue(field: field)
            }
        case .marinerScore:
            guard comparison.contains(operatorValue) else { return unsupported() }
            switch value {
            case let .number(number):
                return (0...100).contains(number) ? nil : .outOfRange(field: field)
            case let .float(amount):
                guard amount.isFinite else { return .nonFiniteNumber(field: field) }
                return (0.0...100.0).contains(amount) ? nil : .outOfRange(field: field)
            default:
                return .invalidValue(field: field)
            }
        case .addedWithinDays:
            guard operatorValue == .eq else { return unsupported() }
            guard case let .number(days) = value else { return .invalidValue(field: field) }
            return days > 0 ? nil : .outOfRange(field: field)
        case .unmatched:
            guard operatorValue == .eq else { return unsupported() }
            guard case .bool = value else { return .invalidValue(field: field) }
            return nil
        case .watched:
            guard operatorValue == .eq else { return unsupported() }
            guard case .bool = value else { return .invalidValue(field: field) }
            return nil
        case .company, .network:
            guard operatorValue == .contains else { return unsupported() }
            return text()
        case .originalLanguage, .country:
            guard [BrowseFilterOperator.eq, .inList, .notIn].contains(operatorValue) else {
                return unsupported()
            }
            return membership.contains(operatorValue) ? list() : text()
        case .providerScore:
            guard comparison.contains(operatorValue) else { return unsupported() }
            guard case let .providerScore(provider, metric, threshold) = value else {
                return .invalidValue(field: field)
            }
            guard !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  BrowseScoreMetric(rawValue: metric) != nil else {
                return .invalidValue(field: field)
            }
            guard threshold.isFinite else { return .nonFiniteNumber(field: field) }
            return (0.0...100.0).contains(threshold) ? nil : .outOfRange(field: field)
        }
    }
}
