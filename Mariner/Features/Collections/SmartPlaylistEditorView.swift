import MarinerKit
import SwiftUI

func formatRuleNumber(_ number: Double) -> String {
    if number.isFinite, number == number.rounded(), abs(number) < Double(Int.max) {
        return String(Int(number))
    }
    return String(number)
}

let smartPlaylistContentRatings = [
    "G", "PG", "PG-13", "R", "NC-17", "TV-Y", "TV-Y7", "TV-G", "TV-PG", "TV-14", "TV-MA",
]

struct ChoiceOption: Identifiable, Hashable {
    let id: String
    let label: String
}

struct RuleEditorOptions {
    let genres: [ChoiceOption]
    let libraries: [ChoiceOption]
    let personNames: [String: String]
    let peopleResults: [Person]
}

/// Create or edit a smart playlist: name, multi-key sort, live match count and
/// the full recursive AND/OR rule tree. Unfamiliar stored rules and sort
/// tokens are preserved when unrelated parts are edited.
struct SmartPlaylistEditorView: View {
    @MarinerStrings private var strings
    let playlist: SmartPlaylist?
    let client: MarinerClient
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @Environment(HomeStore.self) private var home
    @Environment(\.marinerLayout) private var layout
    @State private var name: String
    @State private var draft: SmartPlaylistDraft
    @State private var personQuery = ""
    @State private var store = SmartPlaylistsStore()
    @State private var lookup = SmartPlaylistLookupStore()
    @State private var preview = SmartPlaylistPreviewStore()

    private struct PreviewIdentity: Hashable {
        let rules: JSONValue?
        let sorts: [String]
    }

    init(playlist: SmartPlaylist?, client: MarinerClient, onSaved: @escaping () -> Void) {
        self.playlist = playlist
        self.client = client
        self.onSaved = onSaved
        _name = State(initialValue: playlist?.name ?? "")
        _draft = State(initialValue: SmartPlaylistDraft(playlist))
    }

    private var libraries: [MediaLibrary] {
        guard case let .loaded(feed) = home.state else { return [] }
        return feed.libraries
    }

    private var ruleOptions: RuleEditorOptions {
        RuleEditorOptions(
            genres: lookup.genres.map { ChoiceOption(id: $0.id, label: $0.name) },
            libraries: libraries.map { ChoiceOption(id: $0.id, label: $0.name) },
            personNames: lookup.personNames,
            peopleResults: lookup.peopleResults
        )
    }

    private var personIDs: [String] {
        SmartPlaylistRuleSummary.personIDs(in: draft.rules)
    }

    private var personIDsKey: String {
        personIDs.joined(separator: ",")
    }

    private var previewIdentity: PreviewIdentity {
        PreviewIdentity(rules: draft.previewRules, sorts: draft.sorts)
    }

    private var rootGroup: SmartPlaylistRuleGroup? {
        if case let .group(group) = draft.root.kind { return group }
        return nil
    }

    private var previewLabel: String {
        if preview.errorMessage != nil { return strings.collections.previewFailed }
        if preview.isLoading || preview.total == nil { return strings.collections.previewLoading }
        return strings.smartPlaylistPreviewCount(preview.total ?? 0)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(strings.collections.builderHint)
                        .font(.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)

                    MarinerField(label: strings.collections.nameLabel) {
                        TextField(strings.smartPlaylists.namePlaceholder, text: $name)
                            .autocorrectionDisabled()
                    }

                    sortSection
                    previewSection
                    rulesSection

                    if let errorMessage = store.mutationError {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(MarinerPalette.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        save()
                    } label: {
                        HStack(spacing: 8) {
                            if store.isMutating {
                                ProgressView().tint(MarinerPalette.onPrimary)
                            }
                            Text(strings.collections.savePlaylist)
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(
                        store.isMutating
                            || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
                .padding(MarinerSpacing.xl)
                .marinerContentWidth()
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(playlist == nil ? strings.collections.newPlaylistTitle : strings.collections.editPlaylistTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.smartPlaylists.cancel) { dismiss() }
                }
            }
        }
        .task {
            await lookup.loadGenres(client: client)
        }
        .task {
            await home.load(client: client)
        }
        .task(id: personIDsKey) {
            await lookup.loadPersonNames(ids: personIDs, client: client)
        }
        .task(id: personQuery) {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            await lookup.searchPeople(query: personQuery, client: client)
        }
        .task(id: previewIdentity) {
            let rules = draft.previewRules
            let sorts = draft.sorts
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            await preview.load(rules: rules, sorts: sorts, client: client)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
                dismiss()
            }
        }
        .onChange(of: preview.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .onChange(of: lookup.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    private var sortSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.collections.sortPrimary)
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.textMuted)
            if draft.sortRows.isEmpty {
                Text(strings.smartPlaylists.defaultSort)
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .frame(minHeight: 44)
            }
            ForEach(Array(draft.sortRows.enumerated()), id: \.element.id) { index, row in
                sortRow(row, index: index)
            }
            Button {
                if draft.sortRows.isEmpty {
                    draft.addSort(field: .added, direction: .desc)
                } else {
                    draft.addSort(field: .title, direction: .desc)
                }
            } label: {
                Label(
                    draft.sortRows.isEmpty ? strings.browse.sort : strings.collections.addTiebreaker,
                    systemImage: "plus"
                )
            }
            .buttonStyle(SecondaryButtonStyle())
        }
    }

    @ViewBuilder
    private func sortRow(_ row: SmartPlaylistSortRow, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let field = row.field {
                    Menu {
                        ForEach(SmartPlaylistSortField.allCases) { option in
                            Button {
                                draft.updateSortField(id: row.id, field: option)
                            } label: {
                                if option == field {
                                    Label(strings.smartPlaylistSortFieldLabel(option), systemImage: "checkmark")
                                } else {
                                    Text(strings.smartPlaylistSortFieldLabel(option))
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(strings.smartPlaylistSortFieldLabel(field))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.textFoam)
                        .padding(.horizontal, MarinerSpacing.md)
                        .frame(minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                                .fill(MarinerPalette.surfaceContainer)
                        )
                    }
                    .accessibilityLabel(index == 0 ? strings.collections.sortPrimary : strings.collections.sortThenBy)
                    Button {
                        draft.toggleSortDirection(id: row.id)
                    } label: {
                        Image(systemName: row.direction == .asc ? "arrow.up" : "arrow.down")
                            .frame(width: 44, height: 44)
                            .foregroundStyle(MarinerPalette.textFoam)
                            .background(
                                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                                    .fill(MarinerPalette.surfaceContainer)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.direction == .asc ? strings.collections.sortAscending : strings.collections.sortDescending)
                } else {
                    Text(row.token)
                        .font(.subheadline)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .lineLimit(1)
                        .padding(.horizontal, MarinerSpacing.md)
                        .frame(minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                                .fill(MarinerPalette.surfaceContainer)
                        )
                    Spacer(minLength: 0)
                }
                if draft.sortRows.count > 1 {
                    Button {
                        draft.removeSort(id: row.id)
                    } label: {
                        Image(systemName: "xmark")
                            .frame(width: 44, height: 44)
                            .foregroundStyle(MarinerPalette.textMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.collections.removeSort)
                }
            }
            if let field = row.field, let hint = strings.smartPlaylistSortHint(field) {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var previewSection: some View {
        HStack(spacing: 8) {
            if preview.isLoading || (preview.total == nil && preview.errorMessage == nil) {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
            }
            Text(previewLabel)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(preview.errorMessage == nil ? MarinerPalette.textFoam : MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var rulesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
                Text(strings.browse.filters)
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.textFoam)
            }
            if let root = rootGroup {
                RuleGroupEditorView(
                    group: root,
                    depth: 0,
                    isRoot: true,
                    groupNumber: nil,
                    canRemove: false,
                    options: ruleOptions,
                    personQuery: $personQuery,
                    onSetConjunction: { id, conjunction in
                        draft.setConjunction(groupID: id, conjunction: conjunction)
                    },
                    onAddClause: { id in
                        draft.addClause(toGroup: id)
                    },
                    onAddGroup: { id in
                        _ = draft.addGroup(toGroup: id)
                    },
                    onRemoveNode: { id in
                        draft.removeNode(id: id)
                    },
                    onUpdateClause: { id, clause in
                        draft.updateClause(id: id, clause: clause)
                    }
                )
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !store.isMutating else { return }
        let rules = draft.rules
        let sorts = draft.sorts
        Task {
            if await store.save(
                editing: playlist,
                name: trimmed,
                rules: rules,
                sorts: sorts,
                client: client
            ) != nil {
                onSaved()
                dismiss()
            }
        }
    }
}

private struct RuleGroupEditorView: View {
    @MarinerStrings private var strings
    let group: SmartPlaylistRuleGroup
    let depth: Int
    let isRoot: Bool
    let groupNumber: Int?
    let canRemove: Bool
    let options: RuleEditorOptions
    @Binding var personQuery: String
    let onSetConjunction: (UUID, SmartPlaylistConjunction) -> Void
    let onAddClause: (UUID) -> Void
    let onAddGroup: (UUID) -> Void
    let onRemoveNode: (UUID) -> Void
    let onUpdateClause: (UUID, SmartPlaylistRuleClause) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                matchModeControl
                Spacer(minLength: 0)
                if canRemove {
                    Button {
                        onRemoveNode(group.id)
                    } label: {
                        Image(systemName: "trash")
                            .frame(width: 44, height: 44)
                            .foregroundStyle(MarinerPalette.textMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.collections.removeGroup)
                }
            }
            ForEach(Array(group.children.enumerated()), id: \.element.id) { index, node in
                nodeView(node, index: index)
            }
            HStack(spacing: 8) {
                addButton(title: strings.collections.addRule, symbol: "plus") {
                    onAddClause(group.id)
                }
                if depth < SmartPlaylistDraft.maximumFilterDepth {
                    addButton(title: strings.collections.addGroup, symbol: "folder.badge.plus") {
                        onAddGroup(group.id)
                    }
                }
            }
        }
        .padding(MarinerSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(isRoot ? MarinerPalette.surfaceContainer : MarinerPalette.surfaceContainerHigh)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
    }

    private var matchModeControl: some View {
        let label = groupNumber.map(strings.groupToggleLabel) ?? strings.collections.ruleRootToggle
        return HStack(spacing: 4) {
            matchButton(strings.collections.matchAll, selected: group.conjunction == .and, label: label) {
                onSetConjunction(group.id, .and)
            }
            matchButton(strings.collections.matchAny, selected: group.conjunction == .or, label: label) {
                onSetConjunction(group.id, .or)
            }
        }
    }

    private func matchButton(
        _ title: String,
        selected: Bool,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                .padding(.horizontal, MarinerSpacing.md)
                .frame(minHeight: 44)
                .background(
                    Capsule().fill(selected ? MarinerPalette.accent : MarinerPalette.surfaceContainer)
                )
                .overlay(
                    Capsule().stroke(
                        selected ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.5),
                        lineWidth: 1
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel("\(label), \(title)")
    }

    private func addButton(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(MarinerPalette.accent)
                .padding(.horizontal, MarinerSpacing.sm)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
    }

    private func nodeView(_ node: SmartPlaylistRuleNode, index: Int) -> AnyView {
        switch node.kind {
        case let .clause(clause):
            return AnyView(
                RuleClauseEditorView(
                    clause: clause,
                    index: index + 1,
                    options: options,
                    personQuery: $personQuery,
                    onChange: { updated in onUpdateClause(node.id, updated) },
                    onRemove: { onRemoveNode(node.id) }
                )
            )
        case let .group(nested):
            return AnyView(
                RuleGroupEditorView(
                    group: nested,
                    depth: depth + 1,
                    isRoot: false,
                    groupNumber: index + 1,
                    canRemove: true,
                    options: options,
                    personQuery: $personQuery,
                    onSetConjunction: onSetConjunction,
                    onAddClause: onAddClause,
                    onAddGroup: onAddGroup,
                    onRemoveNode: onRemoveNode,
                    onUpdateClause: onUpdateClause
                )
            )
        case .opaque:
            return AnyView(
                UnsupportedRuleRow(index: index + 1) {
                    onRemoveNode(node.id)
                }
            )        }
    }
}


private struct UnsupportedRuleRow: View {
    @MarinerStrings private var strings
    let index: Int
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(strings.collections.ruleUnsupported)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: onRemove) {
                Image(systemName: "trash")
                    .frame(width: 44, height: 44)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.removeRuleLabel(index))
        }
        .padding(MarinerSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
    }
}


struct ProviderScoreRuleControl: View {
    @MarinerStrings private var strings
    let score: SmartPlaylistProviderScore
    let index: Int
    let onChange: (SmartPlaylistProviderScore) -> Void

    var body: some View {
        let providers = providerOptions(current: score.provider)
        let metrics = metricOptions(provider: score.provider, current: score.metric)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(providers) { option in
                        Button {
                            let nextMetrics = baseMetrics(for: option.id)
                            let nextMetric = nextMetrics.first?.id ?? score.metric
                            onChange(
                                SmartPlaylistProviderScore(
                                    provider: option.id,
                                    metric: nextMetric,
                                    threshold: score.threshold
                                )
                            )
                        } label: {
                            if option.id == score.provider {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    menuLabel(providerLabel(score.provider))
                }
                .accessibilityLabel(strings.smartPlaylistFieldLabel(.providerScore) + ", " + providerLabel(score.provider))
                Menu {
                    ForEach(metrics) { option in
                        Button {
                            onChange(
                                SmartPlaylistProviderScore(
                                    provider: score.provider,
                                    metric: option.id,
                                    threshold: score.threshold
                                )
                            )
                        } label: {
                            if option.id == score.metric {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    menuLabel(metricLabel(score.metric))
                }
                .accessibilityLabel(strings.ruleValueLabel(index) + ", " + metricLabel(score.metric))
            }
            TextField(
                strings.collections.valuePlaceholder,
                text: Binding(
                    get: { score.threshold.map { formatRuleNumber($0) } ?? "" },
                    set: { text in
                        let parsed = Double(text).flatMap { value -> Double? in
                            guard value.isFinite, (0.0...100.0).contains(value) else { return nil }
                            return value
                        }
                        onChange(
                            SmartPlaylistProviderScore(
                                provider: score.provider,
                                metric: score.metric,
                                threshold: parsed
                            )
                        )
                    }
                )
            )
            .textFieldStyle(.plain)
            .keyboardType(.decimalPad)
            .padding(.horizontal, MarinerSpacing.md)
            .frame(minHeight: 44)
            .foregroundStyle(MarinerPalette.textFoam)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .fill(MarinerPalette.surfaceContainerHigh)
            )
            .accessibilityLabel(strings.ruleValueLabel(index))
        }
    }

    private func menuLabel(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(MarinerPalette.textFoam)
        .padding(.horizontal, MarinerSpacing.md)
        .frame(minHeight: 44)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .fill(MarinerPalette.surfaceContainerHigh)
        )
    }

    private func providerOptions(current: String) -> [ChoiceOption] {
        var items = [
            ChoiceOption(id: "tmdb", label: strings.collections.scoreProviderTmdb),
            ChoiceOption(id: "tvdb", label: strings.collections.scoreProviderTvdb),
        ]
        if !items.contains(where: { $0.id == current }) {
            items.append(ChoiceOption(id: current, label: current))
        }
        return items
    }

    private func baseMetrics(for provider: String) -> [ChoiceOption] {
        switch provider {
        case "tmdb":
            return [ChoiceOption(id: "user_rating", label: strings.collections.scoreMetricUser)]
        case "tvdb":
            return [ChoiceOption(id: "popularity", label: strings.collections.scoreMetricPopularity)]
        default:
            return []
        }
    }

    private func metricOptions(provider: String, current: String) -> [ChoiceOption] {
        var items = baseMetrics(for: provider)
        if !current.isEmpty, !items.contains(where: { $0.id == current }) {
            items.append(ChoiceOption(id: current, label: metricLabel(current)))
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
