import Foundation

/// Pure, deterministic editing state for the native browse filter sheet.
/// Text inputs stay raw while editing so malformed values are reported instead
/// of silently disappearing; only a validated draft produces a request tree.
public struct BrowseFilterDraft: Sendable, Equatable {
    public var conjunction: BrowseFilterConjunction
    public var kinds: [String]
    public var watched: Bool?
    public var addedWithinDays: Int?
    public var titleText: String
    public var genres: [String]
    public var contentRatings: [String]
    public var libraries: [String]
    public var people: [String]
    public var yearFromText: String
    public var yearToText: String
    public var ratingMinText: String
    public var ratingMaxText: String
    public var marinerScoreMinText: String
    public var marinerScoreMaxText: String
    public var runtimeMinText: String
    public var runtimeMaxText: String
    public var releaseDateFromText: String
    public var releaseDateToText: String
    public var unmatched: Bool?
    public var companyText: String
    public var networkText: String
    public var languageText: String
    public var countryText: String
    public var provider: String
    public var metric: String
    public var providerThresholdText: String
    public var providerOperator: BrowseFilterOperator

    public static let defaultProvider = "tmdb"
    public static let defaultMetric = BrowseScoreMetric.userRating.rawValue

    public init(filter: BrowseFilter = BrowseFilter()) {
        conjunction = filter.conjunction
        if let legacyKind = filter.kind?.trimmingCharacters(in: .whitespacesAndNewlines),
           !legacyKind.isEmpty {
            kinds = BrowseFilter.normalizedList([legacyKind] + filter.kinds)
        } else {
            kinds = filter.kinds
        }
        watched = filter.watched
        addedWithinDays = filter.addedWithinDays
        titleText = filter.titleContains ?? ""
        genres = filter.genres
        contentRatings = filter.contentRatings
        libraries = filter.libraries
        people = filter.people
        yearFromText = Self.text(filter.yearFrom ?? filter.minimumYear)
        yearToText = Self.text(filter.yearTo)
        ratingMinText = Self.text(filter.ratingMin ?? filter.minimumRating.map(Double.init))
        ratingMaxText = Self.text(filter.ratingMax)
        marinerScoreMinText = Self.text(filter.marinerScoreMin)
        marinerScoreMaxText = Self.text(filter.marinerScoreMax)
        runtimeMinText = Self.text(filter.runtimeMin)
        runtimeMaxText = Self.text(filter.runtimeMax)
        releaseDateFromText = Self.text(filter.releaseDateFrom)
        releaseDateToText = Self.text(filter.releaseDateTo)
        unmatched = filter.unmatched
        companyText = filter.companyContains ?? ""
        networkText = filter.networkContains ?? ""
        languageText = filter.originalLanguage ?? ""
        countryText = filter.country ?? ""
        provider = filter.providerScore?.provider ?? Self.defaultProvider
        metric = filter.providerScore?.metric ?? Self.defaultMetric
        providerThresholdText = filter.providerScore.map { Self.text($0.threshold) } ?? ""
        providerOperator = filter.providerScore?.op ?? .gte
    }

    public mutating func reset() {
        self = BrowseFilterDraft()
    }

    public mutating func toggleKind(_ value: String) {
        kinds = Self.toggled(kinds, value: value)
    }

    public mutating func toggleGenre(_ value: String) {
        genres = Self.toggled(genres, value: value)
    }

    public mutating func toggleContentRating(_ value: String) {
        contentRatings = Self.toggled(contentRatings, value: value)
    }

    public mutating func toggleLibrary(_ value: String) {
        libraries = Self.toggled(libraries, value: value)
    }

    public mutating func togglePerson(_ value: String) {
        people = Self.toggled(people, value: value)
    }

    private static func toggled(_ values: [String], value: String) -> [String] {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return values }
        if let index = values.firstIndex(of: trimmed) {
            var updated = values
            updated.remove(at: index)
            return updated
        }
        return BrowseFilter.normalizedList(values + [trimmed])
    }

    private static func text(_ value: Int?) -> String {
        value.map(String.init) ?? ""
    }

    private static func text(_ value: Double?) -> String {
        guard let value else { return "" }
        if value.isFinite, value == value.rounded(), abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(value)
    }

    private static func trimmed(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasAnySelection: Bool {
        if conjunction != .and { return true }
        if !kinds.isEmpty || watched != nil || addedWithinDays != nil || unmatched != nil { return true }
        if !genres.isEmpty || !contentRatings.isEmpty || !libraries.isEmpty || !people.isEmpty { return true }
        if !Self.trimmed(providerThresholdText).isEmpty { return true }
        for text in [
            titleText, companyText, networkText, languageText, countryText,
            yearFromText, yearToText, ratingMinText, ratingMaxText,
            marinerScoreMinText, marinerScoreMaxText, runtimeMinText, runtimeMaxText,
            releaseDateFromText, releaseDateToText,
        ] where !Self.trimmed(text).isEmpty {
            return true
        }
        return false
    }

    public var isEmpty: Bool { !hasAnySelection }

    private func parseDouble(_ raw: String, field: String) -> Result<Double?, BrowseFilterValidationIssue> {
        let value = Self.trimmed(raw)
        guard !value.isEmpty else { return .success(nil) }
        guard let parsed = Double(value), parsed.isFinite else {
            return .failure(.notANumber(field: field))
        }
        return .success(parsed)
    }

    private func parseWhole(_ raw: String, field: String) -> Result<Int?, BrowseFilterValidationIssue> {
        let value = Self.trimmed(raw)
        guard !value.isEmpty else { return .success(nil) }
        guard let parsed = Double(value), parsed.isFinite else {
            return .failure(.notANumber(field: field))
        }
        guard let whole = Int(exactly: parsed) else {
            return .failure(.notAWholeNumber(field: field))
        }
        return .success(whole)
    }

    public var validationIssue: BrowseFilterValidationIssue? {
        if let addedWithinDays, addedWithinDays <= 0 {
            return .outOfRange(field: BrowseFilterField.addedWithinDays.rawValue)
        }
        let wholeFields: [(String, String, Bool)] = [
            (yearFromText, BrowseFilterField.year.rawValue, false),
            (yearToText, BrowseFilterField.year.rawValue, false),
            (runtimeMinText, BrowseFilterField.runtime.rawValue, true),
            (runtimeMaxText, BrowseFilterField.runtime.rawValue, true),
            (releaseDateFromText, BrowseFilterField.releaseDate.rawValue, true),
            (releaseDateToText, BrowseFilterField.releaseDate.rawValue, true),
        ]
        for (raw, field, nonNegative) in wholeFields {
            switch parseWhole(raw, field: field) {
            case let .failure(issue):
                return issue
            case let .success(value):
                if nonNegative, let value, value < 0 {
                    return .outOfRange(field: field)
                }
            }
        }

        let decimalFields: [(String, String)] = [
            (ratingMinText, BrowseFilterField.rating.rawValue),
            (ratingMaxText, BrowseFilterField.rating.rawValue),
            (marinerScoreMinText, BrowseFilterField.marinerScore.rawValue),
            (marinerScoreMaxText, BrowseFilterField.marinerScore.rawValue),
        ]
        for (raw, field) in decimalFields {
            switch parseDouble(raw, field: field) {
            case let .failure(issue):
                return issue
            case let .success(value):
                if field == BrowseFilterField.marinerScore.rawValue,
                   let value, !(0.0...100.0).contains(value) {
                    return .outOfRange(field: field)
                }
            }
        }

        let threshold = Self.trimmed(providerThresholdText)
        if !threshold.isEmpty {
            guard !Self.trimmed(provider).isEmpty,
                  BrowseScoreMetric(rawValue: metric) != nil else {
                return .invalidProviderScore
            }
            switch parseDouble(threshold, field: BrowseFilterField.providerScore.rawValue) {
            case let .failure(issue):
                return issue
            case let .success(value):
                guard let value, (0.0...100.0).contains(value) else {
                    return .outOfRange(field: BrowseFilterField.providerScore.rawValue)
                }
            }
        }
        return nil
    }

    /// The validated filter in canonical clause order, or nil while a field
    /// still has a validation issue.
    public var appliedFilter: BrowseFilter? {
        guard validationIssue == nil else { return nil }
        var yearFrom: Int?
        var yearTo: Int?
        var ratingMin: Double?
        var ratingMax: Double?
        var marinerMin: Double?
        var marinerMax: Double?
        var runtimeMin: Int?
        var runtimeMax: Int?
        var releaseFrom: Int?
        var releaseTo: Int?
        var threshold: Double?

        if case let .success(value) = parseWhole(yearFromText, field: "year") { yearFrom = value }
        if case let .success(value) = parseWhole(yearToText, field: "year") { yearTo = value }
        if case let .success(value) = parseDouble(ratingMinText, field: "rating") { ratingMin = value }
        if case let .success(value) = parseDouble(ratingMaxText, field: "rating") { ratingMax = value }
        if case let .success(value) = parseDouble(marinerScoreMinText, field: "mariner_score") {
            marinerMin = value
        }
        if case let .success(value) = parseDouble(marinerScoreMaxText, field: "mariner_score") {
            marinerMax = value
        }
        if case let .success(value) = parseWhole(runtimeMinText, field: "runtime") {
            runtimeMin = value
        }
        if case let .success(value) = parseWhole(runtimeMaxText, field: "runtime") {
            runtimeMax = value
        }
        if case let .success(value) = parseWhole(releaseDateFromText, field: "release_date") {
            releaseFrom = value
        }
        if case let .success(value) = parseWhole(releaseDateToText, field: "release_date") {
            releaseTo = value
        }
        if case let .success(value) = parseDouble(providerThresholdText, field: "provider_score") {
            threshold = value
        }

        var providerScore: BrowseProviderScoreFilter?
        if let threshold {
            providerScore = BrowseProviderScoreFilter(
                provider: Self.trimmed(provider),
                metric: metric,
                threshold: threshold,
                op: providerOperator
            )
        }
        func optionalText(_ raw: String) -> String? {
            let value = Self.trimmed(raw)
            return value.isEmpty ? nil : value
        }
        return BrowseFilter(
            conjunction: conjunction,
            watched: watched,
            addedWithinDays: addedWithinDays,
            titleContains: optionalText(titleText),
            kinds: BrowseFilter.normalizedList(kinds),
            genres: BrowseFilter.normalizedList(genres),
            contentRatings: BrowseFilter.normalizedList(contentRatings),
            libraries: BrowseFilter.normalizedList(libraries),
            people: BrowseFilter.normalizedList(people),
            yearFrom: yearFrom,
            yearTo: yearTo,
            ratingMin: ratingMin,
            ratingMax: ratingMax,
            marinerScoreMin: marinerMin,
            marinerScoreMax: marinerMax,
            runtimeMin: runtimeMin,
            runtimeMax: runtimeMax,
            releaseDateFrom: releaseFrom,
            releaseDateTo: releaseTo,
            unmatched: unmatched,
            companyContains: optionalText(companyText),
            networkContains: optionalText(networkText),
            originalLanguage: optionalText(languageText),
            country: optionalText(countryText),
            providerScore: providerScore
        )
    }

    public var appliedCount: Int {
        appliedFilter?.clauseCount ?? 0
    }
}
