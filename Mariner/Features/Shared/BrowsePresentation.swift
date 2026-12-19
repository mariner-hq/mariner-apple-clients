import MarinerKit
import SwiftUI

extension BrowseSortDirection {
    var symbol: String {
        switch self {
        case .asc: "arrow.up"
        case .desc: "arrow.down"
        }
    }
}

extension BrowseSort {
    func displayLabel(in strings: AppStrings) -> String {
        switch self {
        case .titleAsc: return strings.browse.titleAsc
        case .titleDesc: return strings.browse.titleDesc
        case .addedDesc: return strings.browse.recentlyAdded
        case .addedAsc: return strings.browse.oldestAdded
        case .ratingDesc: return strings.browse.highestRated
        case .yearDesc: return strings.browse.newestYear
        case .marinerScoreDesc: return strings.browse.marinerScore
        case .releaseDateDesc: return strings.browse.newestRelease
        default:
            return String(
                format: strings.browse.filterGenericChipFormat,
                field.label(in: strings),
                direction.label(in: strings)
            )
        }
    }
}

/// Screen-level presentation for list surfaces that switch between loading,
/// empty, failure and populated content. Populated content always wins so a
/// refresh or pagination failure never replaces what is already on screen.
enum ListStatePresentation: Equatable {
    case loading
    case failed(String)
    case empty
    case populated

    init(hasItems: Bool, hasLoaded: Bool, isLoading: Bool, errorMessage: String?) {
        if hasItems {
            self = .populated
        } else if let errorMessage {
            self = .failed(errorMessage)
        } else if !hasLoaded || isLoading {
            self = .loading
        } else {
            self = .empty
        }
    }

    var isStandaloneState: Bool {
        switch self {
        case .loading, .failed, .empty: true
        case .populated: false
        }
    }
}

// MARK: - Compound sort editor

/// Adaptive compound sort editor: primary key plus ordered tiebreakers over
/// the verified server field and direction vocabulary.
struct BrowseSortSheet: View {
    @MarinerStrings private var strings
    let sorts: [BrowseSort]
    let defaultSort: BrowseSort
    let onApply: ([BrowseSort]) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft: BrowseSortDraft

    init(
        sorts: [BrowseSort],
        defaultSort: BrowseSort,
        onApply: @escaping ([BrowseSort]) -> Void
    ) {
        self.sorts = sorts
        self.defaultSort = defaultSort
        self.onApply = onApply
        _draft = State(initialValue: BrowseSortDraft(sorts: sorts, defaultSort: defaultSort))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing + 4) {
                    ForEach(Array(draft.sorts.enumerated()), id: \.offset) { index, sort in
                        levelRow(sort, index: index)
                    }

                    Button {
                        draft.addTiebreaker()
                    } label: {
                        Label(strings.browse.addTiebreaker, systemImage: "plus")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(!draft.canAddTiebreaker)
                    .accessibilityLabel(strings.browse.addTiebreaker)

                    Button(strings.browse.apply) {
                        onApply(draft.appliedSorts)
                        dismiss()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.top, MarinerSpacing.xs)
                }
                .padding(layout.density.screenMargin)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(strings.browse.sortTitles)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.common.close) { dismiss() }
                }
            }
        }
    }

    private func levelRow(_ sort: BrowseSort, index: Int) -> some View {
        let label = index == 0 ? strings.browse.sortPrimary : strings.browse.sortThenBy
        let fieldLabel = sort.field.label(in: strings)
        let directionLabel = sort.direction.label(in: strings)
        let fields = draft.availableFields(at: index)
        return VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    fieldMenu(sort: sort, label: label, fieldLabel: fieldLabel, fields: fields, index: index)
                    directionButton(directionLabel: directionLabel, fieldLabel: fieldLabel, index: index)
                    removeButton(index: index)
                }
            } else {
                HStack(spacing: 8) {
                    fieldMenu(sort: sort, label: label, fieldLabel: fieldLabel, fields: fields, index: index)
                    directionButton(directionLabel: directionLabel, fieldLabel: fieldLabel, index: index)
                    removeButton(index: index)
                }
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: layout.focus.borderWidth)
        )
    }

    private func fieldMenu(
        sort: BrowseSort,
        label: String,
        fieldLabel: String,
        fields: [BrowseSortField],
        index: Int
    ) -> some View {
        Menu {
            ForEach(fields) { field in
                Button {
                    draft.setField(field, at: index)
                } label: {
                    if field == sort.field {
                        Label(field.label(in: strings), systemImage: "checkmark")
                    } else {
                        Text(field.label(in: strings))
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(fieldLabel)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, MarinerSpacing.md)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .fill(MarinerPalette.surfaceContainerHigh)
            )
        }
        .accessibilityLabel(label)
        .accessibilityValue(fieldLabel)
    }

    private func directionButton(directionLabel: String, fieldLabel: String, index: Int) -> some View {
        let direction = draft.sorts[index].direction
        return Button {
            draft.toggleDirection(at: index)
        } label: {
            Label(directionLabel, systemImage: direction.symbol)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .padding(.horizontal, MarinerSpacing.md)
                .frame(minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                        .fill(MarinerPalette.surfaceContainerHigh)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.5), lineWidth: layout.focus.borderWidth)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(directionLabel)
        .accessibilityHint(fieldLabel)
    }

    @ViewBuilder
    private func removeButton(index: Int) -> some View {
        if draft.canRemove(at: index) {
            Button(role: .destructive) {
                draft.remove(at: index)
            } label: {
                Image(systemName: "xmark")
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.error)
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                            .fill(MarinerPalette.surfaceContainerHigh)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.browse.removeSort)
        }
    }
}

// MARK: - Active filter chips

struct BrowseFilterChipItem: Identifiable, Equatable {
    let id: String
    let field: String
    let op: String
    let label: String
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

    func chipItems(
        strings: AppStrings,
        locale: Locale = AppLanguage.locale.foundationLocale,
        libraryNames: [String: String] = [:],
        genreNames: [String: String] = [:],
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
                genreNames: genreNames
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

    func summaryLabels(strings: AppStrings) -> [String] {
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
        genreNames: [String: String]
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
            return generic(values.joined(separator: ", "))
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

/// Removable active-filter chips shared by browse and favorites. Flipping the
/// layout direction places chips from the leading edge like native controls.
struct ActiveFilterChipRow: View {
    @MarinerStrings private var strings
    let filter: BrowseFilter
    var hidesKind = false
    var libraryNames: [String: String] = [:]
    var genreNames: [String: String] = [:]
    let onRemove: (String, String) -> Void
    var onClear: (() -> Void)?
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale

    private var chips: [BrowseFilterChipItem] {
        filter.chipItems(
            strings: strings,
            locale: locale,
            libraryNames: libraryNames,
            genreNames: genreNames,
            hidesKind: hidesKind
        )
    }

    var body: some View {
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(chips) { chip in
                        Button {
                            onRemove(chip.field, chip.op)
                        } label: {
                            HStack(spacing: 5) {
                                Text(chip.label)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                                    .accessibilityHidden(true)
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(MarinerPalette.textFoam)
                            .padding(.horizontal, MarinerSpacing.md)
                            .frame(minHeight: 44)
                            .background(
                                Capsule().fill(MarinerPalette.accent.opacity(0.18))
                            )
                            .overlay(
                                Capsule().stroke(
                                    MarinerPalette.accent.opacity(layout.focus.ringOpacity),
                                    lineWidth: layout.focus.borderWidth
                                )
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            String(format: strings.browse.removeFilterNamedFormat, chip.label)
                        )
                    }
                    if let onClear {
                        Button(strings.browse.clearAll, action: onClear)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(MarinerPalette.textFoam)
                            .frame(minHeight: 44)
                            .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}
