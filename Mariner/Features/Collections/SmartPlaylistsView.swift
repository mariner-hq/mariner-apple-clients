import MarinerKit
import SwiftUI

struct SmartPlaylistsView: View {
    let client: MarinerClient

    var body: some View {
        CollectionsOverviewScreen(mode: .smartPlaylists, client: client)
    }
}

struct SmartPlaylistDetailView: View {
    @MarinerStrings private var strings
    let playlistId: String
    let name: String
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @Environment(HomeStore.self) private var home
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var store: SmartPlaylistDetailStore
    @State private var lookup = SmartPlaylistLookupStore()
    @State private var showEditor = false
    @State private var showDeleteConfirm = false
    @State private var isListView = false

    init(playlistId: String, name: String, client: MarinerClient) {
        self.playlistId = playlistId
        self.name = name
        self.client = client
        _store = State(initialValue: SmartPlaylistDetailStore(playlistId: playlistId))
    }

    private var personIDs: [String] {
        SmartPlaylistRuleSummary.personIDs(in: store.playlist?.rules)
    }

    private var personIDsKey: String {
        personIDs.joined(separator: ",")
    }

    private var libraries: [MediaLibrary] {
        guard case let .loaded(feed) = home.state else { return [] }
        return feed.libraries
    }

    private var lookups: SmartPlaylistLookupNames {
        var genreNames: [String: String] = [:]
        for genre in lookup.genres { genreNames[genre.id] = strings.genreName(genre) }
        var libraryNames: [String: String] = [:]
        for library in libraries { libraryNames[library.id] = library.name }
        return SmartPlaylistLookupNames(
            genreNames: genreNames,
            libraryNames: libraryNames,
            personNames: lookup.personNames
        )
    }

    private var hasHeader: Bool {
        store.playlist != nil
    }

    private var isStandalone: Bool {
        if hasHeader { return false }
        if !store.items.isEmpty { return false }
        return true
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: isStandalone) {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                if let playlist = store.playlist {
                    header(playlist)
                }
                content
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.top, MarinerSpacing.sm)
            .padding(.bottom, 32)
            .marinerContentWidth()
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: name)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    isListView.toggle()
                } label: {
                    Image(systemName: isListView ? "square.grid.2x2" : "list.bullet")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(isListView ? strings.browse.gridView : strings.browse.listView)
                Menu {
                    Button {
                        showEditor = true
                    } label: {
                        Label(strings.smartPlaylists.edit, systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label(strings.smartPlaylists.delete, systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(name)
            }
        }
        .task {
            await reload()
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
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .onChange(of: lookup.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .sheet(isPresented: $showEditor) {
            SmartPlaylistEditorView(playlist: store.playlist, client: client) {
                NotificationCenter.default.post(name: .smartPlaylistsDidChange, object: nil)
                Task { await reload() }
            }
        }
        .confirmationDialog(
            strings.smartPlaylists.deleteConfirm,
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(strings.smartPlaylists.delete, role: .destructive) {
                Task { await deletePlaylist() }
            }
            Button(strings.smartPlaylists.cancel, role: .cancel) {}
        }
    }

    private func header(_ playlist: SmartPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(playlist.name)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
            autoUpdatingBadge
            Text(playlist.ruleSummary(strings: strings, lookups: lookups))
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(strings.itemCount(store.total))
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var autoUpdatingBadge: some View {
        HStack(spacing: 5) {
            Image(systemName: "sparkles")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
            Text(strings.collections.autoUpdating)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(MarinerPalette.accent)
        .padding(.horizontal, MarinerSpacing.ten)
        .padding(.vertical, 4)
        .background(Capsule().fill(MarinerPalette.accent.opacity(0.14)))
        .overlay(
            Capsule().stroke(
                MarinerPalette.accent.opacity(layout.focus.ringOpacity),
                lineWidth: layout.focus.borderWidth
            )
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strings.collections.autoUpdatingTooltip)
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && !store.hasLoaded && store.items.isEmpty && store.playlist == nil {
            LoadingStateView(label: strings.common.loading)
        } else if let error = store.loadError, store.items.isEmpty, store.playlist == nil {
            MarinerMessageView(
                title: strings.smartPlaylists.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await reload() } }
            )
        } else if store.items.isEmpty {
            if let error = store.loadError {
                MarinerInlineErrorView(message: error) {
                    Task { await reload() }
                }
            } else {
                MarinerMessageView(
                    title: strings.collections.noMatchesTitle,
                    message: ""
                )
            }
        } else {
            if let error = store.loadError {
                MarinerInlineErrorView(message: error) {
                    Task { await reload() }
                }
            }
            if isListView {
                LazyVStack(spacing: layout.density.rowSpacing) {
                    ForEach(store.items) { entry in
                        ArtworkLink(value: AppRoute(entry: entry)) {
                            BrowseListRow(data: entry.posterCardData(in: strings), client: client)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                LazyVGrid(
                    columns: layout.posterColumns(at: typeSize),
                    alignment: .leading,
                    spacing: layout.density.gridSpacing
                ) {
                    ForEach(store.items) { entry in
                        ArtworkLink(value: AppRoute(entry: entry)) {
                            PosterCardView(data: entry.posterCardData(in: strings), client: client)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if let error = store.loadMoreError {
                MarinerInlineErrorView(message: error) {
                    Task { await store.loadMore(client: client) }
                }
                .padding(.top, MarinerSpacing.sm)
            } else if store.hasMore {
                LoadMoreButton(isLoading: store.isLoadingMore) {
                    Task { await store.loadMore(client: client) }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, MarinerSpacing.md)
            }
        }
    }

    private func reload() async {
        await store.load(client: client)
    }

    private func deletePlaylist() async {
        if await store.delete(client: client) {
            NotificationCenter.default.post(name: .smartPlaylistsDidChange, object: nil)
            dismiss()
        }
    }
}

struct RuleClauseEditorView: View {
    @MarinerStrings private var strings
    let clause: SmartPlaylistRuleClause
    let index: Int
    let options: RuleEditorOptions
    @Binding var personQuery: String
    let onChange: (SmartPlaylistRuleClause) -> Void
    let onRemove: () -> Void

    private var spec: SmartPlaylistFieldSpec { clause.field.spec }

    private var operatorOptions: [SmartPlaylistFilterOperator] {
        let base = spec.operators
        guard !base.isEmpty else { return [] }
        var choices = base
        if !choices.contains(clause.filterOperator) {
            choices.insert(clause.filterOperator, at: 0)
        }
        return choices.count > 1 ? choices : []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                fieldMenu
                if !operatorOptions.isEmpty {
                    operatorMenu
                }
                Spacer(minLength: 0)
                Button(action: onRemove) {
                    Image(systemName: "trash")
                        .frame(width: 44, height: 44)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(strings.removeRuleLabel(index))
            }
            valueControl
        }
        .padding(MarinerSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.3), lineWidth: 1)
        )
    }

    private var fieldMenu: some View {
        Menu {
            ForEach(SmartPlaylistRuleField.allCases) { field in
                Button {
                    onChange(field.makeClause())
                } label: {
                    if field == clause.field {
                        Label(strings.smartPlaylistFieldLabel(field), systemImage: "checkmark")
                    } else {
                        Text(strings.smartPlaylistFieldLabel(field))
                    }
                }
            }
        } label: {
            menuLabel(strings.smartPlaylistFieldLabel(clause.field))
        }
        .accessibilityLabel(strings.ruleFieldLabel(index))
    }

    private var operatorMenu: some View {
        Menu {
            ForEach(operatorOptions) { option in
                Button {
                    update { $0.filterOperator = option }
                } label: {
                    if option == clause.filterOperator {
                        Label(strings.smartPlaylistOperatorLabel(option), systemImage: "checkmark")
                    } else {
                        Text(strings.smartPlaylistOperatorLabel(option))
                    }
                }
            }
        } label: {
            menuLabel(strings.smartPlaylistOperatorLabel(clause.filterOperator))
        }
        .accessibilityLabel(strings.ruleOperatorLabel(index))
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

    private func update(_ transform: (inout SmartPlaylistRuleClause) -> Void) {
        var updated = clause
        transform(&updated)
        onChange(updated)
    }

    @ViewBuilder
    private var valueControl: some View {
        if clause.field == .person {
            personControl
        } else if clause.field == .providerScore {
            providerScoreControl
        } else if spec.valueKind == .number || spec.valueKind == .float {
            numericInput
        } else {
            switch clause.value {
            case .bool(let flag):
                boolControl(flag)
            case .text(let text):
                textField(value: text, placeholder: strings.collections.valuePlaceholder) { newValue in
                    update { $0.value = .text(newValue) }
                }
            case .number(let number):
                numberField(initial: String(number), decimal: false) { text in
                    if let parsed = Int(text), isValidNumber(Double(parsed), field: clause.field) {
                        update { $0.value = .number(parsed) }
                    } else {
                        update { $0.value = .empty(.number) }
                    }
                }
            case .float(let number):
                numberField(initial: formatRuleNumber(number), decimal: true) { text in
                    if let parsed = Double(text), parsed.isFinite, isValidNumber(parsed, field: clause.field) {
                        update { $0.value = .float(parsed) }
                    } else {
                        update { $0.value = .empty(.float) }
                    }
                }
            case .textList(let values):
                listControl(values)
            case .providerScore:
                providerScoreControl
            case let .empty(kind):
                switch kind {
                case .text:
                    textField(value: "", placeholder: strings.collections.valuePlaceholder) { newValue in
                        update { $0.value = .text(newValue) }
                    }
                case .number:
                    numberField(initial: "", decimal: false) { text in
                        if let parsed = Int(text), isValidNumber(Double(parsed), field: clause.field) {
                            update { $0.value = .number(parsed) }
                        } else {
                            update { $0.value = .empty(.number) }
                        }
                    }
                case .float:
                    numberField(initial: "", decimal: true) { text in
                        if let parsed = Double(text), parsed.isFinite, isValidNumber(parsed, field: clause.field) {
                            update { $0.value = .float(parsed) }
                        } else {
                            update { $0.value = .empty(.float) }
                        }
                    }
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

    /// One stable numeric field identity across empty and populated clause
    /// states so typing keeps focus while every keystroke recompiles the draft.
    private var numericInput: some View {
        let decimal = spec.valueKind == .float
        let initial: String
        switch clause.value {
        case let .number(number):
            initial = String(number)
        case let .float(number):
            initial = formatRuleNumber(number)
        default:
            initial = ""
        }
        return numberField(initial: initial, decimal: decimal) { text in
            if decimal {
                if let parsed = Double(text), parsed.isFinite,
                   isValidNumber(parsed, field: clause.field) {
                    update { $0.value = .float(parsed) }
                } else {
                    update { $0.value = .empty(.float) }
                }
            } else {
                if let parsed = Int(text), isValidNumber(Double(parsed), field: clause.field) {
                    update { $0.value = .number(parsed) }
                } else {
                    update { $0.value = .empty(.number) }
                }
            }
        }
    }

    private func textField(
        value: String,
        placeholder: String,
        onChangeText: @escaping (String) -> Void
    ) -> some View {
        TextField(
            placeholder,
            text: Binding(
                get: { value },
                set: { onChangeText($0) }
            )
        )
        .textFieldStyle(.plain)
        .autocorrectionDisabled()
        .padding(.horizontal, MarinerSpacing.md)
        .frame(minHeight: 44)
        .foregroundStyle(MarinerPalette.textFoam)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .fill(MarinerPalette.surfaceContainerHigh)
        )
        .accessibilityLabel(strings.ruleValueLabel(index))
    }

    private func numberField(
        initial: String,
        decimal: Bool,
        onChangeText: @escaping (String) -> Void
    ) -> some View {
        RuleNumericField(
            initial: initial,
            placeholder: strings.collections.valuePlaceholder,
            decimal: decimal,
            accessibilityLabel: strings.ruleValueLabel(index),
            onChange: onChangeText
        )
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

    private func boolControl(_ current: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach([true, false], id: \.self) { flag in
                Button {
                    update { $0.value = .bool(flag) }
                } label: {
                    Text(flag ? strings.collections.watchedYes : strings.collections.watchedNo)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(
                            current == flag ? MarinerPalette.onPrimary : MarinerPalette.textFoam
                        )
                        .padding(.horizontal, MarinerSpacing.md)
                        .frame(minHeight: 44)
                        .background(
                            Capsule().fill(
                                current == flag ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh
                            )
                        )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(current == flag ? .isSelected : [])
                .accessibilityLabel(strings.ruleValueLabel(index) + ", " + (flag ? strings.collections.watchedYes : strings.collections.watchedNo))
            }
        }
    }

    private func listControl(_ values: [String]) -> some View {
        let base: [ChoiceOption]
        switch clause.field {
        case .kind:
            base = [
                ChoiceOption(id: "movie", label: strings.libraryTypes.movie),
                ChoiceOption(id: "tv", label: strings.libraryTypes.tv),
                ChoiceOption(id: "music", label: strings.libraryTypes.music),
                ChoiceOption(id: "other", label: strings.libraryTypes.other),
            ]
        case .contentRating:
            base = smartPlaylistContentRatings.map { ChoiceOption(id: $0, label: $0) }
        case .genre:
            base = options.genres
        case .library:
            base = options.libraries
        default:
            base = []
        }
        var items = base
        for value in values where !items.contains(where: { $0.id == value }) {
            items.append(ChoiceOption(id: value, label: value))
        }
        return VStack(alignment: .leading, spacing: 8) {
            if clause.field == .originalLanguage || clause.field == .country {
                freeformListField(values)
            } else if items.isEmpty {
                Text(strings.collections.emptyRuleOptions)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
            } else {
                FlowLayout(spacing: 8) {
                    ForEach(items) { option in
                        let selected = values.contains(option.id)
                        Button {
                            let next = selected
                                ? values.filter { $0 != option.id }
                                : values + [option.id]
                            update { $0.value = .textList(next) }
                        } label: {
                            Text(option.label)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                                .padding(.horizontal, MarinerSpacing.md)
                                .frame(minHeight: 44)
                                .background(
                                    Capsule().fill(
                                        selected ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh
                                    )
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
                    }
                }
            }
        }
    }

    private func freeformListField(_ values: [String]) -> some View {
        TextField(
            strings.collections.valuePlaceholder,
            text: Binding(
                get: { values.joined(separator: ", ") },
                set: { text in
                    let next = text
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    update { $0.value = .textList(next) }
                }
            )
        )
        .textFieldStyle(.plain)
        .autocorrectionDisabled()
        .padding(.horizontal, MarinerSpacing.md)
        .frame(minHeight: 44)
        .foregroundStyle(MarinerPalette.textFoam)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .fill(MarinerPalette.surfaceContainerHigh)
        )
        .accessibilityLabel(strings.ruleValueLabel(index))
    }

    private var personControl: some View {
        let values: [String]
        if case let .textList(selected) = clause.value {
            values = selected
        } else {
            values = []
        }
        return VStack(alignment: .leading, spacing: 8) {
            if !values.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(values, id: \.self) { id in
                        let name = options.personNames[id] ?? id
                        HStack(spacing: 0) {
                            Text(name)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(MarinerPalette.textFoam)
                                .padding(.leading, MarinerSpacing.md)
                            Button {
                                update { $0.value = .textList(values.filter { $0 != id }) }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.bold))
                                    .frame(width: 44, height: 44)
                                    .foregroundStyle(MarinerPalette.textMuted)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(strings.removePersonNamed(name))
                        }
                        .background(
                            Capsule().fill(MarinerPalette.surfaceContainerHigh)
                        )
                        .overlay(
                            Capsule().stroke(
                                MarinerPalette.accent.opacity(0.5),
                                lineWidth: 1
                            )
                        )
                    }
                }
            }
            TextField(strings.collections.personSearchPlaceholder, text: $personQuery)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .padding(.horizontal, MarinerSpacing.md)
                .frame(minHeight: 44)
                .foregroundStyle(MarinerPalette.textFoam)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                        .fill(MarinerPalette.surfaceContainerHigh)
                )
                .accessibilityLabel(strings.ruleValueLabel(index))
            if !options.peopleResults.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(options.peopleResults) { person in
                        let active = values.contains(person.id)
                        Button {
                            let next = active
                                ? values.filter { $0 != person.id }
                                : values + [person.id]
                            update { $0.value = .textList(next) }
                        } label: {
                            Text(person.name)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(active ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                                .padding(.horizontal, MarinerSpacing.md)
                                .frame(minHeight: 44)
                                .background(
                                    Capsule().fill(
                                        active ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
            }
        }
    }

    private var providerScoreControl: some View {
        let score: SmartPlaylistProviderScore
        if case let .providerScore(current) = clause.value {
            score = current
        } else {
            score = SmartPlaylistProviderScore(provider: "tmdb", metric: "user_rating", threshold: nil)
        }
        return ProviderScoreRuleControl(score: score, index: index) { next in
            update { $0.value = .providerScore(next) }
        }
    }
}
