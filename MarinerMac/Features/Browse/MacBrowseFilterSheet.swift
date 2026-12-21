import MarinerKit
import SwiftUI

/// Native macOS filter editor: recursive AND/OR groups, every verified server
/// field and its supported operators, person lookup, reset, validation and
/// active clause chips. The draft owns all editing and validation rules; views
/// only render the flattened tree rows.
struct MacBrowseFilterSheet: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    let lockedField: SmartPlaylistRuleField?
    let libraries: [MediaLibrary]
    let onApply: (MacBrowseFilterDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var sessionStore: SessionStore?
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var draft: MacBrowseFilterDraft
    @State private var lookup = SmartPlaylistLookupStore()
    @State private var personQuery = ""

    init(
        draft: MacBrowseFilterDraft,
        section: LibrarySection? = nil,
        client: MarinerClient,
        libraries: [MediaLibrary] = [],
        onApply: @escaping (MacBrowseFilterDraft) -> Void
    ) {
        self.client = client
        self.libraries = libraries
        self.onApply = onApply
        lockedField = section == nil ? nil : .kind
        var initial = draft
        if section != nil {
            initial.removeAllClauses(field: .kind)
        }
        _draft = State(initialValue: initial)
    }

    private var personLookupKey: String {
        draft.personIDs().joined(separator: ",")
    }

    private var validationIssue: BrowseFilterValidationIssue? {
        draft.validationIssue()
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                    rows
                    if let issue = validationIssue {
                        validationBanner(issue)
                    }
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.vertical, layout.density.rowSpacing)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            footer
        }
        .frame(minWidth: 720, idealWidth: 820, minHeight: 560, idealHeight: 700)
        .background(MarinerPalette.background)
        .task {
            guard let sessionStore, sessionStore.isCurrent(client) else { return }
            await lookup.loadGenres(client: client)
        }
        .task(id: personLookupKey) {
            let ids = draft.personIDs()
            guard !ids.isEmpty,
                  let sessionStore,
                  sessionStore.isCurrent(client)
            else { return }
            await lookup.loadPersonNames(ids: ids, client: client)
        }
        .task(id: personQuery) {
            let trimmed = personQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 {
                do {
                    try await Task.sleep(for: .milliseconds(250))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled,
                  let sessionStore,
                  sessionStore.isCurrent(client)
            else { return }
            await lookup.searchPeople(query: trimmed, client: client)
        }
        .onChange(of: lookup.authExpired) { _, expired in
            guard expired, let sessionStore, sessionStore.isCurrent(client) else { return }
            sessionStore.handleUnauthorized(for: client)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.browse.filters)
                    .font(MarinerTypography.itemTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(strings.appliedFilterCount(draft.appliedCount))
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(
                        draft.appliedCount > 0 ? MarinerPalette.accent : MarinerPalette.textMuted
                    )
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            MacBrowseIconButton(
                icon: "xmark",
                label: strings.common.close,
                tint: MarinerPalette.textFoam
            ) {
                dismiss()
            }
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.vertical, MarinerSpacing.md)
    }

    private var rows: some View {
        let genreOptions = genreChoiceOptions
        let libraryOptions = libraryChoiceOptions
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            ForEach(draft.displayRows()) { row in
                switch row.kind {
                case let .group(group, depth, isRoot, groupNumber):
                    groupRow(
                        group,
                        depth: depth,
                        isRoot: isRoot,
                        groupNumber: groupNumber
                    )
                case let .clause(clause, depth, ordinal):
                    MacBrowseFilterClauseRow(
                        draft: $draft,
                        clause: clause,
                        ordinal: ordinal,
                        lockedField: lockedField,
                        genreOptions: genreOptions,
                        libraryOptions: libraryOptions,
                        libraryChoicesAvailable: !libraries.isEmpty,
                        genresLoading: lookup.genresLoading,
                        genresError: lookup.genresError,
                        peopleResults: lookup.peopleResults,
                        personNames: lookup.personNames,
                        searchLoading: lookup.searchLoading,
                        searchError: lookup.searchError,
                        personQuery: $personQuery
                    )
                    .padding(.leading, CGFloat(depth) * 16)
                }
            }
        }
    }

    private var genreChoiceOptions: [MacBrowseChoiceOption] {
        var options = lookup.genres.map {
            MacBrowseChoiceOption(id: $0.id, label: strings.genreName($0))
        }
        for id in draft.genreIDs() where !options.contains(where: { $0.id == id }) {
            options.append(MacBrowseChoiceOption(id: id, label: id))
        }
        return options
    }

    private var libraryChoiceOptions: [MacBrowseChoiceOption] {
        var options = libraries.map {
            MacBrowseChoiceOption(id: $0.id, label: $0.name)
        }
        for id in draft.libraryIDs() where !options.contains(where: { $0.id == id }) {
            options.append(MacBrowseChoiceOption(id: id, label: id))
        }
        return options
    }

    private func groupRow(
        _ group: MacBrowseFilterGroupDraft,
        depth: Int,
        isRoot: Bool,
        groupNumber: Int?
    ) -> some View {
        let toggleLabel = groupNumber.map(strings.groupToggleLabel)
            ?? strings.collections.ruleRootToggle
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            if isRoot {
                Text(strings.browse.matchConjunction)
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            chipFlow {
                MacBrowseChoiceChip(
                    title: strings.browse.matchAll,
                    selected: group.conjunction == .and
                ) {
                    draft.setConjunction(groupID: group.id, conjunction: .and)
                }
                .accessibilityLabel("\(toggleLabel), \(strings.browse.matchAll)")

                MacBrowseChoiceChip(
                    title: strings.browse.matchAny,
                    selected: group.conjunction == .or
                ) {
                    draft.setConjunction(groupID: group.id, conjunction: .or)
                }
                .accessibilityLabel("\(toggleLabel), \(strings.browse.matchAny)")
            }
            chipFlow {
                inlineActionButton(
                    title: strings.collections.addRule,
                    symbol: "plus",
                    tint: MarinerPalette.accent
                ) {
                    draft.addClause(toGroup: group.id)
                }
                if depth < SmartPlaylistDraft.maximumGroupDepth {
                    inlineActionButton(
                        title: strings.collections.addGroup,
                        symbol: "folder.badge.plus",
                        tint: MarinerPalette.accent
                    ) {
                        draft.addGroup(toGroup: group.id)
                    }
                }
                if !isRoot {
                    inlineActionButton(
                        title: strings.collections.removeGroup,
                        symbol: "trash",
                        tint: MarinerPalette.error
                    ) {
                        draft.removeNode(id: group.id)
                    }
                }
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(isRoot ? MarinerPalette.surfaceContainer : MarinerPalette.surfaceContainerHigh)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    isRoot
                        ? MarinerPalette.outlineVariant.opacity(0.35)
                        : MarinerPalette.accent.opacity(layout.focus.ringOpacity * 0.6),
                    lineWidth: layout.focus.borderWidth
                )
        )
        .padding(.leading, CGFloat(depth) * 16)
    }

    private func inlineActionButton(
        title: String,
        symbol: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(tint)
                .padding(.horizontal, MarinerSpacing.sm)
                .frame(
                    minHeight: max(44, layout.targets.minimumTargetHeight),
                    alignment: .leading
                )
                .frame(
                    maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
                    alignment: .leading
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func validationBanner(_ issue: BrowseFilterValidationIssue) -> some View {
        let message = issue.localizedMessage(in: strings)
        return HStack(alignment: .top, spacing: MarinerSpacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.warning)
                .accessibilityHidden(true)
            Text(message)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.error.opacity(0.1))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(message)
    }

    private var footer: some View {
        HStack(spacing: MarinerSpacing.sm) {
            Button(strings.browse.clearAll) {
                draft.reset()
                personQuery = ""
            }
            .buttonStyle(MacLibrarySecondaryButtonStyle())
            .disabled(draft.isEmpty)
            .accessibilityLabel(strings.browse.clearAll)

            Spacer(minLength: 0)

            Button(strings.collections.cancel) {
                dismiss()
            }
            .buttonStyle(MacLibrarySecondaryButtonStyle())
            .accessibilityLabel(strings.collections.cancel)
            .keyboardShortcut(.cancelAction)

            Button(strings.browse.apply) {
                guard validationIssue == nil else { return }
                onApply(draft)
                dismiss()
            }
            .buttonStyle(MacBrowsePrimaryButtonStyle())
            .disabled(validationIssue != nil)
            .accessibilityLabel(strings.browse.apply)
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.vertical, MarinerSpacing.md)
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
