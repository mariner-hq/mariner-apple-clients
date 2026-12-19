import Foundation

extension BrowseSortField {
    public func label(in strings: AppStrings) -> String {
        switch self {
        case .title: strings.browse.sortFieldTitle
        case .added: strings.browse.sortFieldAdded
        case .updated: strings.browse.sortFieldUpdated
        case .year: strings.browse.sortFieldYear
        case .releaseDate: strings.browse.sortFieldReleaseDate
        case .rating: strings.browse.sortFieldRating
        case .popularity: strings.browse.sortFieldPopularity
        case .marinerScore: strings.browse.sortFieldMarinerScore
        case .runtime: strings.browse.sortFieldRuntime
        case .size: strings.browse.sortFieldSize
        case .episodeCount: strings.browse.sortFieldEpisodeCount
        case .seasonCount: strings.browse.sortFieldSeasonCount
        case .nextAirDate: strings.browse.sortFieldNextAirDate
        }
    }
}

extension BrowseSortDirection {
    public func label(in strings: AppStrings) -> String {
        switch self {
        case .asc: strings.browse.sortAscending
        case .desc: strings.browse.sortDescending
        }
    }
}

extension BrowseFilterField {
    public func label(in strings: AppStrings) -> String {
        switch self {
        case .title: strings.browse.filterTitle
        case .kind: strings.browse.kind
        case .genre: strings.browse.filterGenre
        case .year: strings.browse.filterYear
        case .rating: strings.browse.filterRating
        case .runtime: strings.browse.sortFieldRuntime
        case .added: strings.browse.sortFieldAdded
        case .addedWithinDays: strings.browse.addedWithin
        case .releaseDate: strings.browse.sortFieldReleaseDate
        case .contentRating: strings.browse.filterContentRating
        case .library: strings.browse.filterLibrary
        case .person: strings.browse.filterPerson
        case .watched: strings.browse.watched
        case .unmatched: strings.browse.filterMetadata
        case .company: strings.browse.filterCompany
        case .network: strings.browse.filterNetwork
        case .originalLanguage: strings.browse.filterLanguage
        case .country: strings.browse.filterCountry
        case .marinerScore: strings.browse.filterMarinerScore
        case .providerScore: strings.browse.filterProviderScore
        }
    }
}

extension BrowseScoreMetric {
    public func label(in strings: AppStrings) -> String {
        switch self {
        case .userRating: strings.browse.scoreMetricUser
        case .criticRating: strings.browse.scoreMetricCritic
        case .popularity: strings.browse.scoreMetricPopularity
        }
    }
}

extension BrowseFilterValidationIssue {
    /// Plain-language validation copy shared by every platform's filter UI.
    public func localizedMessage(in strings: AppStrings) -> String {
        func fieldLabel(_ raw: String) -> String {
            if let field = BrowseFilterField(rawValue: raw) {
                return field.label(in: strings)
            }
            return raw.capitalized
        }
        switch self {
        case let .notANumber(field), let .nonFiniteNumber(field):
            return String(format: strings.browse.validationNumberFormat, fieldLabel(field))
        case let .notAWholeNumber(field):
            return String(format: strings.browse.validationWholeNumberFormat, fieldLabel(field))
        case let .outOfRange(field):
            return String(format: strings.browse.validationRangeFormat, fieldLabel(field))
        case .invalidProviderScore:
            return strings.browse.validationProviderScore
        case .unknownField, .unknownOperator, .listTooLong, .unknownConjunction,
             .emptyGroup, .groupTooWide, .groupTooDeep, .invalidValue,
             .emptyValue, .unsupportedOperator:
            return strings.browse.validationGeneric
        }
    }
}

public struct BrowseFilterChipItem: Identifiable, Equatable {
    public let id: String
    public let field: String
    public let op: String
    public let label: String
}

extension BrowseFilter {
    private static func flatten(_ node: BrowseFilterNode, into result: inout [(String, String, BrowseFilterValue)]) {
        switch node {
        case let .clause(field, op, value):
            result.append((field, op, value))
        case let .group(_, children):
            for child in children { flatten(child, into: &result) }
        }
    }

    public func chipItems(
        strings: AppStrings,
        locale: Locale = AppLanguage.locale.foundationLocale,
        libraryNames: [String: String] = [:],
        genreNames: [String: String] = [:],
        personNames: [String: String] = [:],
        hidesKind: Bool = false
    ) -> [BrowseFilterChipItem] {
        guard let node else { return [] }
        var clauses: [(String, String, BrowseFilterValue)] = []
        Self.flatten(node, into: &clauses)
        var items: [BrowseFilterChipItem] = []
        for (index, clause) in clauses.enumerated() {
            let (fieldRaw, opRaw, value) = clause
            if hidesKind, fieldRaw == BrowseFilterField.kind.rawValue { continue }
            let label = Self.chipLabel(
                fieldRaw: fieldRaw,
                opRaw: opRaw,
                value: value,
                strings: strings,
                locale: locale,
                libraryNames: libraryNames,
                genreNames: genreNames,
                personNames: personNames
            )
            items.append(BrowseFilterChipItem(
                id: "\(fieldRaw)_\(opRaw)_\(index)",
                field: fieldRaw,
                op: opRaw,
                label: label
            ))
        }
        return items
    }

    public func summaryLabels(strings: AppStrings) -> [String] {
        chipItems(strings: strings).map(\.label)
    }

    private static func compactNumber(_ value: Double, locale: Locale) -> String {
        if value.isFinite, value == value.rounded(), abs(value) < 1e15 {
            return Int64(value).formatted(.number.grouping(.never).locale(locale))
        }
        return value.formatted(.number.precision(.fractionLength(0...2)).locale(locale))
    }

    private static func symbol(for op: String) -> String {
        switch BrowseFilterOperator(rawValue: op) {
        case .gt: ">"
        case .gte: "≥"
        case .lt: "<"
        case .lte: "≤"
        case .eq: "="
        case .notEq: "≠"
        default: ""
        }
    }

    private static func kindNames(_ values: [String], strings: AppStrings) -> [String] {
        values.map { raw in
            switch raw {
            case "movie": strings.libraryTypes.movie
            case "tv": strings.libraryTypes.tv
            case "music": strings.libraryTypes.music
            case "other": strings.libraryTypes.other
            default: raw.capitalized
            }
        }
    }

    private static func chipLabel(
        fieldRaw: String,
        opRaw: String,
        value: BrowseFilterValue,
        strings: AppStrings,
        locale: Locale,
        libraryNames: [String: String],
        genreNames: [String: String],
        personNames: [String: String]
    ) -> String {
        let field = BrowseFilterField(rawValue: fieldRaw)
        let fieldLabel = field?.label(in: strings) ?? fieldRaw.capitalized
        func generic(_ amount: String) -> String {
            String(format: strings.browse.filterGenericChipFormat, fieldLabel, amount)
        }
        switch (field, value) {
        case (.unmatched, let .bool(flag)):
            return flag ? strings.browse.filterUnmatched : strings.browse.filterMatchedOrArt
        case (.watched, let .bool(flag)):
            return flag ? strings.browse.watched : strings.browse.unwatched
        case (.addedWithinDays, let .number(days)):
            return String(format: strings.browse.daysFormat, days)
        case (.kind, let .text(text)):
            return generic(kindNames([text], strings: strings).joined(separator: ", "))
        case (.kind, let .textList(values)):
            return generic(kindNames(values, strings: strings).joined(separator: ", "))
        case (.genre, let .textList(values)):
            return generic(values.map { genreNames[$0] ?? $0 }.joined(separator: ", "))
        case (.library, let .textList(values)):
            return generic(values.map { libraryNames[$0] ?? $0 }.joined(separator: ", "))
        case (.person, let .textList(values)):
            return generic(values.map { personNames[$0] ?? $0 }.joined(separator: ", "))
        case (.contentRating, let .textList(values)):
            return generic(values.joined(separator: ", "))
        case (.contentRating, let .text(text)):
            return generic(text)
        case (.title, let .text(text)):
            return String(format: strings.browse.filterTitleChipFormat, text)
        case (.company, let .text(text)),
             (.network, let .text(text)),
             (.originalLanguage, let .text(text)),
             (.country, let .text(text)):
            return generic(text)
        case (.year, let .number(year)):
            if opRaw == BrowseFilterOperator.gte.rawValue {
                return String(format: strings.browse.filterYearFromFormat, year)
            }
            if opRaw == BrowseFilterOperator.lte.rawValue {
                return String(format: strings.browse.filterYearToFormat, year)
            }
            return generic("\(symbol(for: opRaw)) \(year.formatted(.number.grouping(.never).locale(locale)))")
        case (.rating, let .float(rating)):
            let text = compactNumber(rating, locale: locale)
            if opRaw == BrowseFilterOperator.gte.rawValue {
                return String(format: strings.browse.filterRatingMinFormat, text)
            }
            if opRaw == BrowseFilterOperator.lte.rawValue {
                return String(format: strings.browse.filterRatingMaxFormat, text)
            }
            return generic("\(symbol(for: opRaw)) \(text)")
        case (.rating, let .number(rating)):
            let text = compactNumber(Double(rating), locale: locale)
            if opRaw == BrowseFilterOperator.gte.rawValue {
                return String(format: strings.browse.filterRatingMinFormat, text)
            }
            if opRaw == BrowseFilterOperator.lte.rawValue {
                return String(format: strings.browse.filterRatingMaxFormat, text)
            }
            return generic("\(symbol(for: opRaw)) \(text)")
        case (.providerScore, let .providerScore(provider, metric, threshold)):
            let metricLabel = BrowseScoreMetric(rawValue: metric)?.label(in: strings) ?? metric
            let detail = "\(provider) \(metricLabel) \(symbol(for: opRaw)) \(compactNumber(threshold, locale: locale))"
            return String(format: strings.browse.filterProviderScoreChipFormat, detail)
        case (_, let .number(number)):
            return generic("\(symbol(for: opRaw)) \(number.formatted(.number.grouping(.never).locale(locale)))")
        case (_, let .float(number)):
            return generic("\(symbol(for: opRaw)) \(compactNumber(number, locale: locale))")
        case (_, let .bool(flag)):
            return generic(flag ? strings.browse.watched : strings.browse.unwatched)
        case (_, let .text(text)):
            return generic(text)
        case (_, let .textList(values)):
            return generic(values.joined(separator: ", "))
        case (_, let .providerScore(provider, metric, threshold)):
            return generic("\(provider) \(metric) \(compactNumber(threshold, locale: locale))")
        }
    }
}
