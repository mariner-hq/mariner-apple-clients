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
        case let .notANumber(field), let .invalidValue(field), let .emptyValue(field),
             let .nonFiniteNumber(field), let .unsupportedOperator(field, _):
            return String(format: strings.browse.validationNumberFormat, fieldLabel(field))
        case let .notAWholeNumber(field):
            return String(format: strings.browse.validationWholeNumberFormat, fieldLabel(field))
        case let .outOfRange(field):
            return String(format: strings.browse.validationRangeFormat, fieldLabel(field))
        case .invalidProviderScore:
            return strings.browse.validationProviderScore
        case .unknownField, .unknownOperator, .listTooLong, .unknownConjunction,
             .emptyGroup, .groupTooWide, .groupTooDeep:
            return strings.browse.validationGeneric
        }
    }
}
