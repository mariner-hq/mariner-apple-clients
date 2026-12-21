import MarinerKit
import SwiftUI

/// Create or edit a smart playlist: name, multi-key sort, verified debounced
/// match preview and the full recursive AND/OR rule tree. Editing uses the
/// shared `SmartPlaylistDraft` so unfamiliar stored rule nodes and sort tokens
/// survive untouched when unrelated parts change.
struct MacSmartPlaylistEditorView: View {
    @MarinerStrings private var strings
    let playlist: SmartPlaylist?
    let home: HomeStore
    let session: SessionStore.Session
    let onSaved: () -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.dismiss) private var dismiss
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

    init(
        playlist: SmartPlaylist?,
        home: HomeStore,
        session: SessionStore.Session,
        onSaved: @escaping () -> Void
    ) {
        self.playlist = playlist
        self.home = home
        self.session = session
        self.onSaved = onSaved
        _name = State(initialValue: playlist?.name ?? "")
        _draft = State(initialValue: SmartPlaylistDraft(playlist))
    }

    private var libraries: [MediaLibrary] {
        guard case let .loaded(feed) = home.state else { return [] }
        return feed.libraries
    }

    private var ruleOptions: MacRuleEditorOptions {
        MacRuleEditorOptions(
            genres: lookup.genres.map {
                MacCollectionChoice(id: $0.id, label: strings.genreName($0))
            },
            libraries: libraries.map {
                MacCollectionChoice(id: $0.id, label: $0.name)
            },
            personNames: lookup.personNames,
            peopleResults: lookup.peopleResults
        )
    }

    private var personIDsKey: String {
        SmartPlaylistRuleSummary.personIDs(in: draft.rules).joined(separator: ",")
    }

    private var previewIdentity: PreviewIdentity {
        PreviewIdentity(rules: draft.previewRules, sorts: draft.sorts)
    }

    private var rootGroup: SmartPlaylistRuleGroup? {
        if case let .group(group) = draft.root.kind { return group }
        return nil
    }

    private var previewLabel: String {
        MacCollectionsPresentation.smartPlaylistPreviewLabel(
            isLoading: preview.isLoading,
            total: preview.total,
            errorMessage: preview.errorMessage,
            strings: strings
        )
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && !store.isMutating
    }

    var body: some View {
        VStack(spacing: 0) {
            MacCollectionsSheetHeader(
                title: playlist == nil
                    ? strings.collections.newPlaylistTitle
                    : strings.collections.editPlaylistTitle,
                onClose: { dismiss() }
            )
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                    Text(strings.collections.builderHint)
                        .font(MarinerTypography.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    nameSection
                    sortSection
                    previewSection
                    rulesSection
                    if let errorMessage = store.mutationError {
                        Text(errorMessage)
                            .font(MarinerTypography.footnote)
                            .foregroundStyle(MarinerPalette.error)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isStaticText)
                    }
                    MacCollectionActionButton(
                        title: strings.collections.savePlaylist,
                        primary: true,
                        expands: true,
                        isBusy: store.isMutating,
                        isEnabled: canSave,
                        accessibilityLabel: strings.collections.savePlaylist,
                        action: save
                    )
                    .padding(.top, MarinerSpacing.xs)
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.vertical, layout.density.rowSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .macLibraryContentWidth()
            }
            .scrollIndicators(.hidden)
        }
        .frame(minWidth: 560, idealWidth: 680, minHeight: 480, idealHeight: 640)
        .background(MarinerPalette.background)
        .task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await lookup.loadGenres(client: session.client)
                guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
                await home.load(client: session.client)
            }
        }
        .task(id: personIDsKey) {
            let ids = SmartPlaylistRuleSummary.personIDs(in: draft.rules)
            guard !ids.isEmpty else { return }
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await lookup.loadPersonNames(ids: ids, client: session.client)
            }
        }
        .task(id: personQuery) {
            let query = personQuery
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await lookup.searchPeople(query: query, client: session.client)
            }
        }
        .task(id: previewIdentity) {
            let rules = draft.previewRules
            let sorts = draft.sorts
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await preview.load(rules: rules, sorts: sorts, client: session.client)
            }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                let wasCurrent = MacCollectionSessionGate.isCurrent(session, in: sessionStore)
                MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
                if wasCurrent { dismiss() }
            }
        }
        .onChange(of: preview.authExpired) { _, expired in
            if expired {
                MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
            }
        }
        .onChange(of: lookup.authExpired) { _, expired in
            if expired {
                MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
            }
        }
    }

    private var nameSection: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing) {
            Text(strings.collections.nameLabel)
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
            MacCollectionTextField(
                placeholder: strings.smartPlaylists.namePlaceholder,
                text: $name,
                accessibilityLabel: strings.collections.nameLabel
            )
        }
    }

    private var sortSection: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.collections.sortPrimary)
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
            if draft.sortRows.isEmpty {
                Text(strings.smartPlaylists.defaultSort)
                    .font(MarinerTypography.subheadline)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .frame(minHeight: 44)
            }
            ForEach(Array(draft.sortRows.enumerated()), id: \.element.id) { index, row in
                MacSmartPlaylistSortRowView(
                    row: row,
                    index: index,
                    canRemove: draft.sortRows.count > 1,
                    onField: { field in draft.updateSortField(id: row.id, field: field) },
                    onToggle: { draft.toggleSortDirection(id: row.id) },
                    onRemove: { draft.removeSort(id: row.id) }
                )
            }
            MacCollectionActionButton(
                title: draft.sortRows.isEmpty
                    ? strings.browse.sort
                    : strings.collections.addTiebreaker,
                symbol: "plus",
                primary: false,
                accessibilityLabel: draft.sortRows.isEmpty
                    ? strings.browse.sort
                    : strings.collections.addTiebreaker
            ) {
                if draft.sortRows.isEmpty {
                    draft.addSort(field: .added, direction: .desc)
                } else {
                    draft.addSort(field: .title, direction: .desc)
                }
            }
        }
    }

    private var previewSection: some View {
        HStack(spacing: MarinerSpacing.sm) {
            if preview.isLoading || (preview.total == nil && preview.errorMessage == nil) {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityHidden(true)
            }
            Text(previewLabel)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(
                    preview.errorMessage == nil ? MarinerPalette.textFoam : MarinerPalette.error
                )
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var rulesSection: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            HStack(spacing: MarinerSpacing.sm) {
                Image(systemName: "sparkles")
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
                Text(strings.browse.filters)
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if let root = rootGroup {
                MacRuleGroupEditorView(
                    group: root,
                    depth: 0,
                    isRoot: true,
                    groupNumber: nil,
                    options: ruleOptions,
                    draft: $draft,
                    personQuery: $personQuery
                )
            }
        }
    }

    private func save() {
        let trimmed = trimmedName
        guard !trimmed.isEmpty, !store.isMutating else { return }
        let rules = draft.rules
        let sorts = draft.sorts
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                let saved = await store.save(
                    editing: playlist,
                    name: trimmed,
                    rules: rules,
                    sorts: sorts,
                    client: session.client
                )
                guard saved != nil,
                      MacCollectionSessionGate.isCurrent(session, in: sessionStore)
                else { return }
                onSaved()
                dismiss()
            }
        }
    }
}

/// One multi-key sort row. Familiar fields expose a localized field menu and
/// direction control; unfamiliar stored tokens stay visible and unchanged.
struct MacSmartPlaylistSortRowView: View {
    @MarinerStrings private var strings
    let row: SmartPlaylistSortRow
    let index: Int
    let canRemove: Bool
    let onField: (SmartPlaylistSortField) -> Void
    let onToggle: () -> Void
    let onRemove: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
                if let field = row.field {
                    fieldMenu(field)
                    MacCollectionIconButton(
                        symbol: row.direction == .asc ? "arrow.up" : "arrow.down",
                        label: row.direction == .asc
                            ? strings.collections.sortAscending
                            : strings.collections.sortDescending,
                        action: onToggle
                    )
                } else {
                    Text(row.token)
                        .font(MarinerTypography.subheadline)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, MarinerSpacing.md)
                        .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                        .background(
                            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                                .fill(MarinerPalette.surfaceContainer)
                        )
                }
                if canRemove {
                    MacCollectionIconButton(
                        symbol: "xmark",
                        label: strings.collections.removeSort,
                        action: onRemove
                    )
                }
            }
            if let field = row.field, let hint = strings.smartPlaylistSortHint(field) {
                Text(hint)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func fieldMenu(_ field: SmartPlaylistSortField) -> some View {
        Menu {
            ForEach(SmartPlaylistSortField.allCases) { option in
                Button {
                    onField(option)
                } label: {
                    let title = strings.smartPlaylistSortFieldLabel(option)
                    if option == field {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(strings.smartPlaylistSortFieldLabel(field))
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
                    .fill(MarinerPalette.surfaceContainer)
            )
        }
        .accessibilityLabel(
            index == 0 ? strings.collections.sortPrimary : strings.collections.sortThenBy
        )
    }
}
