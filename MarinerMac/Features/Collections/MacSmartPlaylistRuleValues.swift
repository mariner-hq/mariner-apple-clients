import MarinerKit
import SwiftUI

/// Value editor for one smart playlist clause, matching the server's verified
/// field, operator and value vocabulary.
struct MacRuleClauseValueView: View {
    @MarinerStrings private var strings
    let clause: SmartPlaylistRuleClause
    let index: Int
    let options: MacRuleEditorOptions
    @Binding var personQuery: String
    let onChange: (SmartPlaylistRuleClause) -> Void
    @Environment(\.marinerLayout) private var layout

    private var spec: SmartPlaylistFieldSpec { clause.field.spec }

    var body: some View {
        valueControl
    }

    @ViewBuilder
    private var valueControl: some View {
        if clause.field == .person {
            MacRulePersonControl(
                clause: clause,
                index: index,
                options: options,
                personQuery: $personQuery,
                onChange: onChange
            )
        } else if clause.field == .providerScore {
            MacRuleProviderScoreControl(clause: clause, index: index, onChange: onChange)
        } else if spec.valueKind == .number || spec.valueKind == .float {
            numericInput
        } else {
            switch clause.value {
            case .bool(let flag):
                boolControl(flag)
            case .text(let text):
                textField(value: text)
            case .number, .float:
                numericInput
            case .textList(let values):
                listControl(values)
            case .providerScore:
                providerScoreControl
            case .empty(let kind):
                switch kind {
                case .text:
                    textField(value: "")
                case .number, .float:
                    numericInput
                case .textList:
                    listControl([])
                case .providerScore:
                    providerScoreControl
                case .bool:
                    boolControl(false)
                }
            }
        }
    }

    private func updateValue(_ value: SmartPlaylistRuleValue) {
        var updated = clause
        updated.value = value
        onChange(updated)
    }

    /// One stable numeric field identity across empty and populated states so
    /// typing keeps focus while every keystroke recompiles the draft.
    private var numericInput: some View {
        let decimal = spec.valueKind == .float
        let initial: String
        switch clause.value {
        case let .number(number):
            initial = String(number)
        case let .float(number):
            initial = MacCollectionsPresentation.formatRuleNumber(number)
        default:
            initial = ""
        }
        return MacRuleNumericField(
            initial: initial,
            placeholder: strings.collections.valuePlaceholder,
            accessibilityLabel: strings.ruleValueLabel(index)
        ) { text in
            if decimal {
                if let parsed = Double(text), parsed.isFinite,
                   isValidNumber(parsed, field: clause.field) {
                    updateValue(.float(parsed))
                } else {
                    updateValue(.empty(.float))
                }
            } else if let parsed = Int(text), isValidNumber(Double(parsed), field: clause.field) {
                updateValue(.number(parsed))
            } else {
                updateValue(.empty(.number))
            }
        }
        .id(clause.field)
    }

    /// Server bounds for numeric rule values: added-within must be positive
    /// and Mariner score is a 0-100 value. Rating accepts any finite number.
    private func isValidNumber(_ value: Double, field: SmartPlaylistRuleField) -> Bool {
        guard value.isFinite else { return false }
        switch field {
        case .addedWithinDays:
            return value > 0
        case .marinerScore:
            return (0.0...100.0).contains(value)
        default:
            return true
        }
    }

    private func textField(value: String) -> some View {
        MacCollectionTextField(
            placeholder: strings.collections.valuePlaceholder,
            text: Binding(
                get: { value },
                set: { updateValue(.text($0)) }
            ),
            accessibilityLabel: strings.ruleValueLabel(index)
        )
    }

    private func boolControl(_ current: Bool) -> some View {
        MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
            ForEach([true, false], id: \.self) { flag in
                let title = flag ? strings.collections.watchedYes : strings.collections.watchedNo
                Button {
                    updateValue(.bool(flag))
                } label: {
                    Text(title)
                        .font(MarinerTypography.footnoteSemibold)
                        .foregroundStyle(
                            current == flag ? MarinerPalette.onPrimary : MarinerPalette.textFoam
                        )
                        .padding(.horizontal, MarinerSpacing.md)
                        .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                        .background(
                            Capsule().fill(
                                current == flag
                                    ? MarinerPalette.accent
                                    : MarinerPalette.surfaceContainerHigh
                            )
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(current == flag ? .isSelected : [])
                .accessibilityLabel(strings.ruleValueLabel(index) + ", " + title)
            }
        }
    }

    private func baseChoices() -> [MacCollectionChoice] {
        switch clause.field {
        case .kind:
            return [
                MacCollectionChoice(id: "movie", label: strings.libraryTypes.movie),
                MacCollectionChoice(id: "tv", label: strings.libraryTypes.tv),
                MacCollectionChoice(id: "music", label: strings.libraryTypes.music),
                MacCollectionChoice(id: "other", label: strings.libraryTypes.other),
            ]
        case .contentRating:
            return macSmartPlaylistContentRatings.map {
                MacCollectionChoice(id: $0, label: $0)
            }
        case .genre:
            return options.genres
        case .library:
            return options.libraries
        default:
            return []
        }
    }

    private func listControl(_ values: [String]) -> some View {
        var items = baseChoices()
        for value in values where !items.contains(where: { $0.id == value }) {
            items.append(MacCollectionChoice(id: value, label: value))
        }
        return Group {
            if clause.field == .originalLanguage || clause.field == .country {
                freeformListField(values)
            } else if items.isEmpty {
                Text(strings.collections.emptyRuleOptions)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
                    ForEach(items) { option in
                        let selected = values.contains(option.id)
                        Button {
                            let next = selected
                                ? values.filter { $0 != option.id }
                                : values + [option.id]
                            updateValue(.textList(next))
                        } label: {
                            choiceLabel(option.label, selected: selected)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func choiceLabel(_ label: String, selected: Bool) -> some View {
        Text(label)
            .font(MarinerTypography.footnoteSemibold)
            .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, MarinerSpacing.md)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
            .background(
                Capsule().fill(
                    selected ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh
                )
            )
            .overlay(
                Capsule().stroke(
                    selected ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.5),
                    lineWidth: layout.focus.borderWidth
                )
            )
            .contentShape(Rectangle())
    }

    private func freeformListField(_ values: [String]) -> some View {
        MacCollectionTextField(
            placeholder: strings.collections.valuePlaceholder,
            text: Binding(
                get: { values.joined(separator: ", ") },
                set: { text in
                    let next = text
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    updateValue(.textList(next))
                }
            ),
            accessibilityLabel: strings.ruleValueLabel(index)
        )
    }

    private var providerScoreControl: some View {
        MacRuleProviderScoreControl(clause: clause, index: index, onChange: onChange)
    }
}

/// Person lookup clause: resolved name chips, debounced search field and
/// selectable search hits.
struct MacRulePersonControl: View {
    @MarinerStrings private var strings
    let clause: SmartPlaylistRuleClause
    let index: Int
    let options: MacRuleEditorOptions
    @Binding var personQuery: String
    let onChange: (SmartPlaylistRuleClause) -> Void
    @Environment(\.marinerLayout) private var layout

    private var selectedValues: [String] {
        if case let .textList(values) = clause.value {
            return values
        }
        return []
    }

    private func update(_ values: [String]) {
        var updated = clause
        updated.value = .textList(values)
        onChange(updated)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            let values = selectedValues
            if !values.isEmpty {
                MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
                    ForEach(values, id: \.self) { id in
                        let name = options.personNames[id] ?? id
                        HStack(spacing: 0) {
                            Text(name)
                                .font(MarinerTypography.footnoteSemibold)
                                .foregroundStyle(MarinerPalette.textFoam)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, MarinerSpacing.md)
                            Button {
                                update(values.filter { $0 != id })
                            } label: {
                                Image(systemName: "xmark")
                                    .font(MarinerTypography.captionSemibold)
                                    .frame(
                                        minWidth: max(44, layout.targets.minimumTargetHeight),
                                        minHeight: max(44, layout.targets.minimumTargetHeight)
                                    )
                                    .foregroundStyle(MarinerPalette.textMuted)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(strings.removePersonNamed(name))
                        }
                        .background(Capsule().fill(MarinerPalette.surfaceContainerHigh))
                        .overlay(
                            Capsule().stroke(
                                MarinerPalette.accent.opacity(0.5),
                                lineWidth: layout.focus.borderWidth
                            )
                        )
                    }
                }
            }
            MacCollectionTextField(
                placeholder: strings.collections.personSearchPlaceholder,
                text: $personQuery,
                accessibilityLabel: strings.ruleValueLabel(index)
            )
            if !options.peopleResults.isEmpty {
                MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
                    ForEach(options.peopleResults) { person in
                        let active = values.contains(person.id)
                        Button {
                            let next = active
                                ? values.filter { $0 != person.id }
                                : values + [person.id]
                            update(next)
                        } label: {
                            Text(person.name)
                                .font(MarinerTypography.footnoteSemibold)
                                .foregroundStyle(
                                    active ? MarinerPalette.onPrimary : MarinerPalette.textFoam
                                )
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, MarinerSpacing.md)
                                .frame(
                                    minHeight: max(44, layout.targets.minimumTargetHeight)
                                )
                                .background(
                                    Capsule().fill(
                                        active
                                            ? MarinerPalette.accent
                                            : MarinerPalette.surfaceContainerHigh
                                    )
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
            }
        }
    }
}

/// Provider score clause: provider, metric and 0-100 threshold.
struct MacRuleProviderScoreControl: View {
    @MarinerStrings private var strings
    let clause: SmartPlaylistRuleClause
    let index: Int
    let onChange: (SmartPlaylistRuleClause) -> Void
    @Environment(\.marinerLayout) private var layout

    private var score: SmartPlaylistProviderScore {
        if case let .providerScore(current) = clause.value {
            return current
        }
        return SmartPlaylistProviderScore(provider: "tmdb", metric: "user_rating", threshold: nil)
    }

    private func update(_ next: SmartPlaylistProviderScore) {
        var updated = clause
        updated.value = .providerScore(next)
        onChange(updated)
    }

    var body: some View {
        let current = score
        let providers = providerOptions(current: current.provider)
        let metrics = metricOptions(provider: current.provider, current: current.metric)
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
                Menu {
                    ForEach(providers) { option in
                        Button {
                            let nextMetrics = baseMetrics(for: option.id)
                            let nextMetric = nextMetrics.first?.id ?? current.metric
                            update(
                                SmartPlaylistProviderScore(
                                    provider: option.id,
                                    metric: nextMetric,
                                    threshold: current.threshold
                                )
                            )
                        } label: {
                            if option.id == current.provider {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    menuLabel(providerLabel(current.provider))
                }
                .accessibilityLabel(
                    strings.smartPlaylistFieldLabel(.providerScore)
                        + ", "
                        + providerLabel(current.provider)
                )
                Menu {
                    ForEach(metrics) { option in
                        Button {
                            update(
                                SmartPlaylistProviderScore(
                                    provider: current.provider,
                                    metric: option.id,
                                    threshold: current.threshold
                                )
                            )
                        } label: {
                            if option.id == current.metric {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    menuLabel(metricLabel(current.metric))
                }
                .accessibilityLabel(
                    strings.ruleValueLabel(index) + ", " + metricLabel(current.metric)
                )
            }
            MacRuleNumericField(
                initial: current.threshold.map(MacCollectionsPresentation.formatRuleNumber) ?? "",
                placeholder: strings.collections.valuePlaceholder,
                accessibilityLabel: strings.ruleValueLabel(index)
            ) { text in
                let parsed = Double(text).flatMap { value -> Double? in
                    guard value.isFinite, (0.0...100.0).contains(value) else { return nil }
                    return value
                }
                update(
                    SmartPlaylistProviderScore(
                        provider: current.provider,
                        metric: current.metric,
                        threshold: parsed
                    )
                )
            }
        }
    }

    private func menuLabel(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.up.chevron.down")
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .font(MarinerTypography.subheadlineSemibold)
        .foregroundStyle(MarinerPalette.textFoam)
        .padding(.horizontal, MarinerSpacing.md)
        .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .fill(MarinerPalette.surfaceContainerHigh)
        )
    }

    private func providerOptions(current: String) -> [MacCollectionChoice] {
        var items = [
            MacCollectionChoice(id: "tmdb", label: strings.collections.scoreProviderTmdb),
            MacCollectionChoice(id: "tvdb", label: strings.collections.scoreProviderTvdb),
        ]
        if !items.contains(where: { $0.id == current }) {
            items.append(MacCollectionChoice(id: current, label: current))
        }
        return items
    }

    private func baseMetrics(for provider: String) -> [MacCollectionChoice] {
        switch provider {
        case "tmdb":
            return [
                MacCollectionChoice(
                    id: "user_rating",
                    label: strings.collections.scoreMetricUser
                ),
            ]
        case "tvdb":
            return [
                MacCollectionChoice(
                    id: "popularity",
                    label: strings.collections.scoreMetricPopularity
                ),
            ]
        default:
            return []
        }
    }

    private func metricOptions(provider: String, current: String) -> [MacCollectionChoice] {
        var items = baseMetrics(for: provider)
        if !current.isEmpty, !items.contains(where: { $0.id == current }) {
            items.append(MacCollectionChoice(id: current, label: metricLabel(current)))
        }
        return items
    }

    private func providerLabel(_ raw: String) -> String {
        switch raw {
        case "tmdb": strings.collections.scoreProviderTmdb
        case "tvdb": strings.collections.scoreProviderTvdb
        default: raw
        }
    }

    private func metricLabel(_ raw: String) -> String {
        switch raw {
        case "user_rating": strings.collections.scoreMetricUser
        case "popularity": strings.collections.scoreMetricPopularity
        case "critic_rating": strings.collections.scoreMetricCritic
        default: raw
        }
    }
}

/// Numeric rule input that keeps the viewer's literal text locally while it is
/// being typed, reporting each change so incomplete values stay out of the
/// compiled rule tree until they become valid.
struct MacRuleNumericField: View {
    let initial: String
    let placeholder: String
    let accessibilityLabel: String
    let onChange: (String) -> Void
    @Environment(\.marinerLayout) private var layout
    @FocusState private var isFocused: Bool
    @State private var text: String

    init(
        initial: String,
        placeholder: String,
        accessibilityLabel: String,
        onChange: @escaping (String) -> Void
    ) {
        self.initial = initial
        self.placeholder = placeholder
        self.accessibilityLabel = accessibilityLabel
        self.onChange = onChange
        _text = State(initialValue: initial)
    }

    var body: some View {
        TextField(
            placeholder,
            text: Binding(
                get: { text },
                set: { newValue in
                    text = newValue
                    onChange(newValue)
                }
            )
        )
        .textFieldStyle(.plain)
        .font(MarinerTypography.body)
        .foregroundStyle(MarinerPalette.textFoam)
        .tint(MarinerPalette.accent)
        .autocorrectionDisabled()
        .focused($isFocused)
        .padding(.horizontal, MarinerSpacing.md)
        .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .fill(MarinerPalette.surfaceContainerHigh)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .stroke(
                    isFocused
                        ? MarinerPalette.accent.opacity(layout.focus.ringOpacity)
                        : MarinerPalette.outlineVariant.opacity(0.7),
                    lineWidth: isFocused ? layout.focus.ringWidth : layout.focus.borderWidth
                )
        )
        .accessibilityLabel(accessibilityLabel)
    }
}
