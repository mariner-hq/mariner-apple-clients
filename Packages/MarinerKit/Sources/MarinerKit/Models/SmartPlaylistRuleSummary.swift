import Foundation

/// Lookup tables that let a stored rule tree read as names instead of server
/// ids. Missing entries fall back to the stored id, never an empty label.
public struct SmartPlaylistLookupNames: Sendable, Hashable {
    public var genreNames: [String: String]
    public var libraryNames: [String: String]
    public var personNames: [String: String]

    public init(
        genreNames: [String: String] = [:],
        libraryNames: [String: String] = [:],
        personNames: [String: String] = [:]
    ) {
        self.genreNames = genreNames
        self.libraryNames = libraryNames
        self.personNames = personNames
    }
}

public extension SmartPlaylist {
    func ruleSummary(
        strings: AppStrings,
        lookups: SmartPlaylistLookupNames = SmartPlaylistLookupNames()
    ) -> String {
        SmartPlaylistRuleSummary.summary(rules: rules, strings: strings, lookups: lookups)
    }
}

/// Pure, localized summary of a stored smart-playlist filter tree, mirroring
/// the Web detail page's `summarizeFilterNode`.
public enum SmartPlaylistRuleSummary {
    public static func summary(
        rules: JSONValue?,
        strings: AppStrings,
        lookups: SmartPlaylistLookupNames = SmartPlaylistLookupNames()
    ) -> String {
        guard let rules, rules != .null else {
            return strings.collections.matchesEverything
        }
        let rendered = summarizeNode(rules, strings: strings, lookups: lookups)
        return rendered.isEmpty ? strings.collections.matchesEverything : rendered
    }

    /// Person ids referenced by `person` clauses anywhere in the tree, in
    /// encounter order and deduplicated, for name resolution.
    public static func personIDs(in rules: JSONValue?) -> [String] {
        var seen = Set<String>()
        var ids: [String] = []
        func walk(_ value: JSONValue?) {
            guard let value, case let .object(object) = value else { return }
            if object["kind"]?.stringValue == "clause",
               object["field"]?.stringValue == SmartPlaylistRuleField.person.rawValue,
               case let .object(tagged)? = object["value"],
               tagged["type"]?.stringValue == "text_list",
               case let .array(values)? = tagged["value"] {
                for entry in values {
                    if let id = entry.stringValue, seen.insert(id).inserted {
                        ids.append(id)
                    }
                }
                return
            }
            if case let .array(children)? = object["children"] {
                for child in children { walk(child) }
            }
        }
        walk(rules)
        return ids
    }

    private static func summarizeNode(
        _ node: JSONValue,
        strings: borrowing AppStrings,
        lookups: borrowing SmartPlaylistLookupNames
    ) -> String {
        guard case let .object(object) = node else {
            return strings.collections.ruleUnsupported
        }
        switch object["kind"]?.stringValue {
        case "clause":
            return summarizeClause(object, strings: strings, lookups: lookups)
        case "group":
            guard case let .array(children)? = object["children"] else {
                return strings.collections.ruleUnsupported
            }
            var parts: [String] = []
            for child in children {
                let part = summarizeNode(child, strings: strings, lookups: lookups)
                if !part.isEmpty {
                    parts.append(part)
                }
            }
            guard !parts.isEmpty else { return strings.collections.matchesEverything }
            let conjunction = object["conjunction"]?.stringValue == "or"
                ? strings.collections.ruleConjunctionOr
                : strings.collections.ruleConjunctionAnd
            return parts.joined(separator: " \(conjunction) ")
        default:
            return strings.collections.ruleUnsupported
        }
    }

    private static func summarizeClause(
        _ object: [String: JSONValue],
        strings: borrowing AppStrings,
        lookups: borrowing SmartPlaylistLookupNames
    ) -> String {
        guard let fieldRaw = object["field"]?.stringValue,
              let field = SmartPlaylistRuleField(rawValue: fieldRaw),
              let valueJSON = object["value"],
              let value = SmartPlaylistRuleValue(json: valueJSON) else {
            return strings.collections.ruleUnsupported
        }
        let label = fieldLabel(field, strings: strings)
        let filterOperatorLabel: String?
        if let operatorRaw = object["operator"]?.stringValue,
           let filterOperator = SmartPlaylistFilterOperator(rawValue: operatorRaw) {
            filterOperatorLabel = operatorLabel(filterOperator, strings: strings)
        } else {
            filterOperatorLabel = nil
        }

        switch value {
        case .bool(let flag):
            if field == .watched {
                return flag ? strings.collections.ruleWatched : strings.collections.ruleNotWatched
            }
            if field == .unmatched {
                return fieldSummary(
                    label,
                    operatorLabel: filterOperatorLabel,
                    value: flag ? strings.collections.watchedYes : strings.collections.watchedNo,
                    strings: strings
                )
            }
            return fieldSummary(label, operatorLabel: filterOperatorLabel, value: flag ? strings.collections.watchedYes : strings.collections.watchedNo, strings: strings)
        case let .textList(values):
            var resolved: [String] = []
            resolved.reserveCapacity(values.count)
            for entry in values {
                resolved.append(resolveListValue(field, value: entry, lookups: lookups, strings: strings))
            }
            return fieldSummary(
                label,
                operatorLabel: filterOperatorLabel,
                value: resolved.joined(separator: ", "),
                strings: strings
            )
        case let .text(text):
            return fieldSummary(label, operatorLabel: filterOperatorLabel, value: text, strings: strings)
        case let .number(number):
            if field == .addedWithinDays {
                return String(format: strings.collections.ruleAddedFormat, number)
            }
            return fieldSummary(
                label,
                operatorLabel: filterOperatorLabel,
                value: String(number),
                strings: strings
            )
        case let .float(number):
            return fieldSummary(
                label,
                operatorLabel: filterOperatorLabel,
                value: formatNumber(number),
                strings: strings
            )
        case let .providerScore(score):
            let threshold = score.threshold.map(formatNumber) ?? ""
            return fieldSummary(
                label,
                operatorLabel: filterOperatorLabel,
                value: "\(score.provider) \(score.metric) \(threshold)".trimmingCharacters(in: .whitespaces),
                strings: strings
            )
        case .empty:
            return ""
        }
    }

    private static func resolveListValue(
        _ field: SmartPlaylistRuleField,
        value: String,
        lookups: borrowing SmartPlaylistLookupNames,
        strings: borrowing AppStrings
    ) -> String {
        switch field {
        case .genre:
            return lookups.genreNames[value] ?? value
        case .library:
            return lookups.libraryNames[value] ?? value
        case .person:
            return lookups.personNames[value] ?? value
        case .kind:
            switch value {
            case "movie": return strings.libraryTypes.movie
            case "tv": return strings.libraryTypes.tv
            case "music": return strings.libraryTypes.music
            case "other": return strings.libraryTypes.other
            default: return value
            }
        default:
            return value
        }
    }

    private static func fieldSummary(
        _ field: String,
        operatorLabel: String?,
        value: String,
        strings: borrowing AppStrings
    ) -> String {
        if let operatorLabel {
            return String(format: strings.collections.ruleFieldSummaryFormat, field, operatorLabel, value)
        }
        return String(format: strings.collections.ruleFieldValueFormat, field, value)
    }

    private static func formatNumber(_ number: Double) -> String {
        if number.isFinite, number == number.rounded(), abs(number) < Double(Int.max) {
            return String(Int(number))
        }
        return String(number)
    }

    private static func fieldLabel(_ field: SmartPlaylistRuleField, strings: borrowing AppStrings) -> String {
        strings.smartPlaylistFieldLabel(field)
    }

    private static func operatorLabel(
        _ filterOperator: SmartPlaylistFilterOperator,
        strings: borrowing AppStrings
    ) -> String {
        strings.smartPlaylistOperatorLabel(filterOperator)
    }
}

public extension AppStrings {
    func smartPlaylistFieldLabel(_ field: SmartPlaylistRuleField) -> String {
        switch field {
        case .title: collections.ruleFieldTitle
        case .kind: collections.ruleFieldKind
        case .genre: collections.ruleFieldGenre
        case .year: collections.ruleFieldYear
        case .rating: collections.ruleFieldRating
        case .marinerScore: collections.ruleFieldMarinerScore
        case .runtime: collections.ruleFieldRuntime
        case .added: collections.ruleFieldAdded
        case .releaseDate: collections.ruleFieldReleaseDate
        case .addedWithinDays: collections.ruleFieldAddedWithinDays
        case .contentRating: collections.ruleFieldContentRating
        case .library: collections.ruleFieldLibrary
        case .person: collections.ruleFieldPerson
        case .company: collections.ruleFieldCompany
        case .network: collections.ruleFieldNetwork
        case .originalLanguage: collections.ruleFieldOriginalLanguage
        case .country: collections.ruleFieldCountry
        case .providerScore: collections.ruleFieldProviderScore
        case .watched: collections.ruleFieldWatched
        case .unmatched: collections.ruleFieldUnmatched
        }
    }

    func smartPlaylistOperatorLabel(_ filterOperator: SmartPlaylistFilterOperator) -> String {
        switch filterOperator {
        case .contains: collections.operatorContains
        case .eq: collections.operatorEq
        case .notEq: collections.operatorNotEq
        case .gt: collections.operatorGt
        case .gte: collections.operatorGte
        case .lt: collections.operatorLt
        case .lte: collections.operatorLte
        case .inList: collections.operatorIn
        case .notInList: collections.operatorNotIn
        }
    }

    func smartPlaylistSortFieldLabel(_ field: SmartPlaylistSortField) -> String {
        switch field {
        case .title: collections.sortTitle
        case .added: collections.sortAdded
        case .updated: collections.sortUpdated
        case .year: collections.sortYear
        case .releaseDate: collections.sortReleaseDate
        case .rating: collections.sortRating
        case .popularity: collections.sortPopularity
        case .marinerScore: collections.sortMarinerScore
        case .runtime: collections.sortRuntime
        case .size: collections.sortSize
        case .episodeCount: collections.sortEpisodes
        case .seasonCount: collections.sortSeasons
        case .nextAirDate: collections.sortNextAir
        }
    }

    func smartPlaylistSortHint(_ field: SmartPlaylistSortField) -> String? {
        switch field {
        case .rating: collections.sortRatingHint
        case .popularity: collections.sortPopularityHint
        case .marinerScore: collections.sortMarinerScoreHint
        default: nil
        }
    }
}
