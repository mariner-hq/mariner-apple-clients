import MarinerKit
import SwiftUI

struct MacBrowseChoiceOption: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
}

/// One editable clause card inside the macOS recursive filter sheet. Supported
/// operators and value controls come from the verified shared field specs.
struct MacBrowseFilterClauseRow: View {
    @MarinerStrings private var strings
    @Binding var draft: MacBrowseFilterDraft
    let clause: MacBrowseFilterClauseDraft
    let ordinal: Int
    let lockedField: SmartPlaylistRuleField?
    let genreOptions: [MacBrowseChoiceOption]
    let libraryOptions: [MacBrowseChoiceOption]
    let libraryChoicesAvailable: Bool
    let genresLoading: Bool
    let genresError: String?
    let peopleResults: [Person]
    let personNames: [String: String]
    let searchLoading: Bool
    let searchError: String?
    @Binding var personQuery: String
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection

    private static let contentRatings = [
        "G", "PG", "PG-13", "R", "NC-17",
        "TV-Y", "TV-Y7", "TV-G", "TV-PG", "TV-14", "TV-MA",
    ]
    private static let providerIDs = ["tmdb", "tvdb"]

    private var spec: SmartPlaylistFieldSpec { clause.field.spec }
    private var fieldLabel: String { strings.smartPlaylistFieldLabel(clause.field) }
    private var operatorOptions: [SmartPlaylistFilterOperator] {
        let options = MacBrowseFilterClauseDraft.supportedOperators(for: clause.field)
        return options.count > 1 ? options : []
    }
    private var fieldOptions: [SmartPlaylistRuleField] {
        SmartPlaylistRuleField.allCases.filter { $0 != lockedField || $0 == clause.field }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            header
            valueControl
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainerHigh)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: layout.focus.borderWidth)
        )
    }

    @ViewBuilder
    private var header: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                HStack(spacing: MarinerSpacing.sm) {
                    fieldMenu
                    Spacer(minLength: 0)
                    removeButton
                }
                operatorControl
            }
        } else {
            HStack(spacing: MarinerSpacing.sm) {
                fieldMenu
                operatorControl
                Spacer(minLength: 0)
                removeButton
            }
        }
    }

    private var fieldMenu: some View {
        Menu {
            ForEach(fieldOptions) { field in
                Button {
                    draft.setField(clauseID: clause.id, field: field)
                } label: {
                    if field == clause.field {
                        Label(strings.smartPlaylistFieldLabel(field), systemImage: "checkmark")
                    } else {
                        Text(strings.smartPlaylistFieldLabel(field))
                    }
                }
            }
        } label: {
            MacBrowseMenuLabel(title: fieldLabel)
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel(strings.ruleFieldLabel(ordinal))
        .accessibilityValue(fieldLabel)
    }

    @ViewBuilder
    private var operatorControl: some View {
        if !operatorOptions.isEmpty {
            Menu {
                ForEach(operatorOptions) { option in
                    Button {
                        draft.setOperator(clauseID: clause.id, op: option)
                    } label: {
                        if option == clause.op {
                            Label(
                                strings.smartPlaylistOperatorLabel(option),
                                systemImage: "checkmark"
                            )
                        } else {
                            Text(strings.smartPlaylistOperatorLabel(option))
                        }
                    }
                }
            } label: {
                MacBrowseMenuLabel(title: strings.smartPlaylistOperatorLabel(clause.op))
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel(strings.ruleOperatorLabel(ordinal))
            .accessibilityValue(strings.smartPlaylistOperatorLabel(clause.op))
        } else if spec.control != .bool {
            Text(strings.smartPlaylistOperatorLabel(clause.op))
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.onSurfaceVariant)
                .padding(.horizontal, MarinerSpacing.md)
                .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer)
                )
                .accessibilityLabel(strings.ruleOperatorLabel(ordinal))
                .accessibilityValue(strings.smartPlaylistOperatorLabel(clause.op))
        }
    }

    private var removeButton: some View {
        MacBrowseIconButton(
            icon: "trash",
            label: strings.removeRuleLabel(ordinal)
        ) {
            draft.removeNode(id: clause.id)
        }
    }

    @ViewBuilder
    private var valueControl: some View {
        switch spec.control {
        case .text:
            textValueField(placeholder: textPlaceholder)
        case .number, .float:
            textValueField(placeholder: strings.collections.valuePlaceholder)
        case .bool:
            boolControl
        case .list:
            listControl
        case .person:
            personControl
        case .providerScore:
            providerScoreControl
        }
    }

    private var textPlaceholder: String {
        switch clause.field {
        case .title: strings.browse.filterTitleValue
        case .company: strings.browse.filterCompanyValue
        case .network: strings.browse.filterNetworkValue
        case .originalLanguage: strings.browse.filterLanguageValue
        case .country: strings.browse.filterCountryValue
        default: strings.collections.valuePlaceholder
        }
    }

    private var textBinding: Binding<String> {
        Binding(
            get: { draft.clause(id: clause.id)?.text ?? clause.text },
            set: { newValue in
                draft.updateClause(id: clause.id) { $0.text = newValue }
            }
        )
    }

    private func textValueField(placeholder: String) -> some View {
        MacBrowseTextField(
            placeholder: placeholder,
            text: textBinding,
            accessibilityLabel: strings.ruleValueLabel(ordinal)
        )
    }

    private var boolControl: some View {
        let labels = boolLabels
        return chipFlow {
            ForEach([true, false], id: \.self) { flag in
                choiceChip(
                    title: flag == true ? labels.trueLabel : labels.falseLabel,
                    selected: clause.bool == flag
                ) {
                    draft.updateClause(id: clause.id) { $0.bool = flag }
                }
            }
        }
    }

    private var boolLabels: (trueLabel: String, falseLabel: String) {
        switch clause.field {
        case .watched:
            return (strings.browse.watched, strings.browse.unwatched)
        case .unmatched:
            return (strings.browse.filterUnmatched, strings.browse.filterMatchedOrArt)
        default:
            return (strings.collections.watchedYes, strings.collections.watchedNo)
        }
    }

    private var listControl: some View {
        let options = listOptions
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            if clause.field == .library, !libraryChoicesAvailable {
                freeformListField
            } else if options.isEmpty {
                if genresLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.accent)
                        .accessibilityLabel(strings.common.loading)
                } else if let genresError, clause.field == .genre {
                    Text(genresError)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(strings.collections.emptyRuleOptions)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                chipFlow {
                    ForEach(options) { option in
                        choiceChip(
                            title: option.label,
                            selected: clause.list.contains(option.id)
                        ) {
                            draft.toggleListValue(clauseID: clause.id, value: option.id)
                        }
                    }
                }
            }
        }
    }

    private var listOptions: [MacBrowseChoiceOption] {
        var base: [MacBrowseChoiceOption]
        switch clause.field {
        case .kind:
            base = [
                MacBrowseChoiceOption(id: "movie", label: strings.libraryTypes.movie),
                MacBrowseChoiceOption(id: "tv", label: strings.libraryTypes.tv),
                MacBrowseChoiceOption(id: "music", label: strings.libraryTypes.music),
                MacBrowseChoiceOption(id: "other", label: strings.libraryTypes.other),
            ]
        case .contentRating:
            base = Self.contentRatings.map { MacBrowseChoiceOption(id: $0, label: $0) }
        case .genre:
            base = genreOptions
        case .library:
            base = libraryOptions
        default:
            base = []
        }
        for selected in clause.list where !base.contains(where: { $0.id == selected }) {
            base.append(MacBrowseChoiceOption(id: selected, label: selected))
        }
        return base
    }

    private var freeformListBinding: Binding<String> {
        Binding(
            get: {
                let values = draft.clause(id: clause.id)?.list ?? clause.list
                return values.joined(separator: ", ")
            },
            set: { raw in
                let values = raw
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                draft.updateClause(id: clause.id) { $0.list = BrowseFilter.normalizedList(values) }
            }
        )
    }

    private var freeformListField: some View {
        MacBrowseTextField(
            placeholder: strings.browse.filterLibrary,
            text: freeformListBinding,
            accessibilityLabel: strings.ruleValueLabel(ordinal)
        )
    }

    private var personControl: some View {
        let selected = clause.list
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            if !selected.isEmpty {
                chipFlow {
                    ForEach(selected, id: \.self) { id in
                        let name = personNames[id] ?? id
                        Button {
                            draft.toggleListValue(clauseID: clause.id, value: id)
                        } label: {
                            HStack(spacing: 4) {
                                Text(name)
                                    .font(MarinerTypography.footnoteSemibold)
                                    .foregroundStyle(MarinerPalette.textFoam)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Image(systemName: "xmark")
                                    .font(MarinerTypography.caption2.weight(.bold))
                                    .foregroundStyle(MarinerPalette.textMuted)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, MarinerSpacing.md)
                            .frame(
                                minHeight: max(44, layout.targets.minimumTargetHeight),
                                alignment: .leading
                            )
                            .frame(
                                maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
                                alignment: .leading
                            )
                            .background(Capsule().fill(MarinerPalette.surfaceContainer))
                            .overlay(
                                Capsule().stroke(
                                    MarinerPalette.accent.opacity(layout.focus.ringOpacity),
                                    lineWidth: layout.focus.borderWidth
                                )
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            String(format: strings.collections.removePersonFormat, name)
                        )
                    }
                }
            }
            MacBrowseTextField(
                placeholder: strings.collections.personSearchPlaceholder,
                text: $personQuery,
                accessibilityLabel: strings.ruleValueLabel(ordinal)
            )
            if searchLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.common.loading)
            } else if let searchError, peopleResults.isEmpty {
                Text(searchError)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !peopleResults.isEmpty {
                chipFlow {
                    ForEach(peopleResults) { person in
                        choiceChip(
                            title: person.name,
                            selected: selected.contains(person.id)
                        ) {
                            draft.toggleListValue(clauseID: clause.id, value: person.id)
                        }
                    }
                }
            }
        }
    }

    private var providerScoreControl: some View {
        let providerTitle = strings.smartPlaylistFieldLabel(.providerScore)
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            chipFlow {
                Menu {
                    ForEach(providerMenuOptions, id: \.id) { option in
                        Button {
                            selectProvider(option.id)
                        } label: {
                            if option.id == clause.provider {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    MacBrowseMenuLabel(title: providerLabel(clause.provider))
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("\(providerTitle), \(strings.browse.scoreMetricLabel)")
                .accessibilityValue(providerLabel(clause.provider))

                Menu {
                    ForEach(metricMenuOptions, id: \.id) { option in
                        Button {
                            draft.updateClause(id: clause.id) { $0.metric = option.id }
                        } label: {
                            if option.id == clause.metric {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    MacBrowseMenuLabel(title: metricLabel(clause.metric))
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel(strings.browse.scoreMetricLabel)
                .accessibilityValue(metricLabel(clause.metric))
            }
            MacBrowseTextField(
                placeholder: "0-100",
                text: textBinding,
                accessibilityLabel: strings.browse.scoreThresholdLabel
            )
        }
    }

    private var providerMenuOptions: [MacBrowseChoiceOption] {
        var options = [
            MacBrowseChoiceOption(id: "tmdb", label: strings.browse.scoreProviderTmdb),
            MacBrowseChoiceOption(id: "tvdb", label: strings.browse.scoreProviderTvdb),
        ]
        if !options.contains(where: { $0.id == clause.provider }) {
            options.append(MacBrowseChoiceOption(id: clause.provider, label: clause.provider))
        }
        return options
    }

    private var metricMenuOptions: [MacBrowseChoiceOption] {
        var options = BrowseScoreMetric.allCases.map {
            MacBrowseChoiceOption(id: $0.rawValue, label: $0.label(in: strings))
        }
        if !options.contains(where: { $0.id == clause.metric }) {
            options.append(MacBrowseChoiceOption(id: clause.metric, label: clause.metric))
        }
        return options
    }

    private func selectProvider(_ provider: String) {
        draft.updateClause(id: clause.id) { clause in
            clause.provider = provider
            if provider == "tvdb" {
                clause.metric = BrowseScoreMetric.popularity.rawValue
            } else if provider == "tmdb" {
                clause.metric = BrowseScoreMetric.userRating.rawValue
            }
        }
    }

    private func providerLabel(_ raw: String) -> String {
        switch raw {
        case "tmdb": strings.browse.scoreProviderTmdb
        case "tvdb": strings.browse.scoreProviderTvdb
        default: raw
        }
    }

    private func metricLabel(_ raw: String) -> String {
        BrowseScoreMetric(rawValue: raw)?.label(in: strings) ?? raw
    }

    private func choiceChip(
        title: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        MacBrowseChoiceChip(title: title, selected: selected, action: action)
            .accessibilityLabel("\(strings.ruleValueLabel(ordinal)), \(title)")
    }

    @ViewBuilder
    private func chipFlow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                content()
            }
        } else {
            MacBrowseFlowLayout(
                spacing: MarinerSpacing.sm,
                mirrorForRightToLeft: layoutDirection == .rightToLeft
            ) {
                content()
            }
        }
    }
}
