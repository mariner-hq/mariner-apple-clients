import MarinerKit
import Observation
import SwiftUI

/// Presentation state for the macOS search sheet. The shell owns one instance
/// so closing the sheet to open a person or media target keeps the query,
/// scope and settled results when search is reopened for the same session.
@MainActor
@Observable
final class MacSearchState {
    var query = ""
    var scope: SearchScope = .all
    let store = SearchStore()

    func restrictScopes(to allowed: [SearchScope]) {
        let effective = MacDiscoveryPolicy.effectiveSearchScope(scope, allowedScopes: allowed)
        guard effective != scope else { return }
        scope = effective
        store.clear()
    }
}

/// Effective search scopes for a navigation set or explicit gate. An empty
/// allow-list means all scopes, while a disabled People gate always removes
/// the People scope (falling back to All) even when the caller kept default
/// scopes.
enum MacSearchScopePolicy {
    static func effectiveScopes(
        allowedScopes: [SearchScope],
        canSearchPeople: Bool
    ) -> [SearchScope] {
        let scopes = allowedScopes.isEmpty ? SearchScope.allCases : allowedScopes
        guard !canSearchPeople else { return scopes }
        let filtered = scopes.filter { $0 != .people }
        return filtered.isEmpty ? [.all] : filtered
    }
}

/// Global search presented from the shell toolbar or Cmd-K. Uses the shared
/// `SearchStore` for debounced requests, scope tabs, suggestions, pagination
/// and stale-response fencing. Media results open detail pages and matched
/// people open person detail when the navigation set allows discovery routes;
/// the sheet state lives in the shell so opening a result preserves the query.
struct MacSearchView: View {
    @MarinerStrings private var strings
    let home: HomeStore
    let session: SessionStore.Session
    let search: MacSearchState
    var allowedScopes: [SearchScope] = SearchScope.allCases
    var canOpenPeople = true
    let onOpen: (MacMediaTarget) -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @FocusState private var isQueryFocused: Bool

    init(
        home: HomeStore,
        session: SessionStore.Session,
        search: MacSearchState? = nil,
        allowedScopes: [SearchScope] = SearchScope.allCases,
        canOpenPeople: Bool = true,
        onOpen: @escaping (MacMediaTarget) -> Void
    ) {
        self.home = home
        self.session = session
        self.search = search ?? MacSearchState()
        self.allowedScopes = allowedScopes
        self.canOpenPeople = canOpenPeople
        self.onOpen = onOpen
    }

    private var availableScopes: [SearchScope] {
        MacSearchScopePolicy.effectiveScopes(
            allowedScopes: allowedScopes,
            canSearchPeople: canOpenPeople
        )
    }

    private var activeScope: SearchScope {
        MacDiscoveryPolicy.effectiveSearchScope(search.scope, allowedScopes: availableScopes)
    }

    private var allowsPeople: Bool {
        availableScopes.contains(.people)
    }

    private var trimmedQuery: String {
        search.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var presentation: SearchPresentation {
        SearchPresentation(
            hasQuery: !trimmedQuery.isEmpty,
            scope: activeScope,
            isCurrent: search.store.matches(query: trimmedQuery, scope: activeScope),
            results: search.store.results,
            errorMessage: search.store.errorMessage,
            hasMore: search.store.hasMore
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            searchField
            scopeSelector
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
                .padding(.top, MarinerSpacing.md)
            ScrollView {
                content
                    .padding(.horizontal, layout.density.screenMargin)
                    .padding(.vertical, layout.density.rowSpacing)
                    .frame(maxWidth: .infinity)
                    .macLibraryContentWidth()
            }
            .scrollIndicators(.hidden)
        }
        .frame(minWidth: 720, idealWidth: 820, minHeight: 520, idealHeight: 620)
        .background(MarinerPalette.background)
        .task(id: "\(search.query)|\(activeScope.rawValue)") {
            await runSearch()
        }
        .task {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            isQueryFocused = true
        }
        .onAppear {
            search.restrictScopes(to: availableScopes)
        }
        .onChange(of: availableScopes) { _, newValue in
            search.restrictScopes(to: newValue)
        }
        .onChange(of: search.store.authExpired, initial: true) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.sm) {
            Text(strings.search.title)
                .font(MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(MarinerTypography.iconBody)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(strings.common.close)
            .help(strings.common.close)
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, layout.density.rowSpacing)
    }

    private var searchField: some View {
        HStack(spacing: MarinerSpacing.sm) {
            Image(systemName: "magnifyingglass")
                .font(MarinerTypography.iconBody)
                .foregroundStyle(isQueryFocused ? MarinerPalette.accent : MarinerPalette.textMuted)
                .accessibilityHidden(true)
            TextField(
                strings.search.placeholder,
                text: Binding(
                    get: { search.query },
                    set: { search.query = $0 }
                )
            )
                .textFieldStyle(.plain)
                .font(MarinerTypography.body)
                .foregroundStyle(MarinerPalette.textFoam)
                .tint(MarinerPalette.accent)
                .autocorrectionDisabled()
                .focused($isQueryFocused)
                .accessibilityLabel(strings.search.placeholder)
        }
        .padding(.horizontal, layout.density.cardPadding)
        .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    isQueryFocused
                        ? MarinerPalette.accent.opacity(layout.focus.ringOpacity)
                        : MarinerPalette.outlineVariant.opacity(0.7),
                    lineWidth: isQueryFocused
                        ? layout.focus.ringWidth
                        : layout.focus.borderWidth
                )
        )
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, MarinerSpacing.sm)
    }

    private var scopeSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: MarinerSpacing.sm) {
                ForEach(availableScopes) { option in
                    scopeChip(option)
                }
            }
            .padding(.vertical, 2)
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, MarinerSpacing.md)
    }

    private func scopeChip(_ option: SearchScope) -> some View {
        let selected = activeScope == option
        return Button {
            search.scope = option
        } label: {
            Text(scopeTitle(option))
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, MarinerSpacing.lg)
                .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                .background(
                    Capsule().fill(
                        selected ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh
                    )
                )
                .overlay(
                    Capsule().stroke(
                        selected
                            ? MarinerPalette.accent
                            : MarinerPalette.outlineVariant.opacity(0.6),
                        lineWidth: selected ? layout.focus.ringWidth : layout.focus.borderWidth
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(scopeTitle(option))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func scopeTitle(_ option: SearchScope) -> String {
        switch option {
        case .all: strings.search.all
        case .movie: strings.search.movies
        case .tv: strings.search.tvShows
        case .people: strings.search.people
        }
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .discovery:
            discoveryContent
        case .loading:
            MacLibraryLoadingView(label: strings.common.loading)
        case let .failed(error):
            MacLibraryMessageView(
                title: strings.search.title,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: retrySearch
            )
        case let .empty(results):
            VStack(spacing: layout.density.rowSpacing) {
                if let suggestion = results.suggestion?.trimmedNonEmpty {
                    suggestionButton(suggestion)
                }
                MacLibraryMessageView(
                    title: strings.search.noResultsTitle,
                    message: strings.search.noResultsMessage
                )
            }
        case let .tabEmpty(results, tabScope):
            VStack(spacing: layout.density.rowSpacing) {
                if let suggestion = results.suggestion?.trimmedNonEmpty {
                    suggestionButton(suggestion)
                }
                MacLibraryMessageView(
                    title: strings.searchTabEmptyTitle(scopeTitle(tabScope)),
                    message: strings.search.tabEmptyBody,
                    actionTitle: strings.search.showAllResults,
                    action: { search.scope = .all }
                )
            }
        case let .filteredEmptyYet(results):
            filteredEmptyContent(results)
        case let .peopleOnly(results):
            VStack(spacing: layout.density.rowSpacing) {
                if let suggestion = results.suggestion?.trimmedNonEmpty {
                    suggestionButton(suggestion)
                }
                if allowsPeople {
                    MacLibraryMessageView(
                        title: strings.search.noMediaFoundTitle,
                        message: strings.searchPeopleMatched(results.people.count),
                        actionTitle: strings.search.viewPeople,
                        action: { search.scope = .people }
                    )
                } else {
                    MacLibraryMessageView(
                        title: strings.search.noResultsTitle,
                        message: strings.search.noResultsMessage
                    )
                }
            }
        case let .results(results):
            resultsContent(results)
        }
    }

    @ViewBuilder
    private var discoveryContent: some View {
        let featured: [LibraryEntry] = {
            guard case let .loaded(feed) = home.state else { return [] }
            return feed.videoFeed.featured.filter { activeScope.includes($0) }
        }()
        if featured.isEmpty {
            MacLibraryMessageView(title: strings.more.search, message: strings.search.placeholder)
        } else {
            VStack(alignment: .leading, spacing: MarinerSpacing.md) {
                Text(strings.home.featured)
                    .font(MarinerTypography.itemTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                mediaGrid(featured)
            }
        }
    }

    private func resultsContent(_ results: SearchResponse) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            if let suggestion = results.suggestion?.trimmedNonEmpty {
                suggestionButton(suggestion)
            }
            if let errorMessage = search.store.errorMessage {
                MacLibraryInlineErrorView(message: errorMessage, retry: retrySearch)
            }
            Text(strings.searchResultCount(resultsCount(results)))
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
            if activeScope == .people {
                LazyVStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    ForEach(results.people) { person in
                        if allowsPeople {
                            MacLibraryPersonRow(
                                person: person,
                                client: session.client,
                                onOpen: {
                                    onOpen(MacMediaTarget.person(id: person.id, name: person.name))
                                }
                            )
                        } else {
                            MacLibraryPersonRow(
                                person: person,
                                client: session.client,
                                onOpen: nil
                            )
                        }
                    }
                }
                .padding(.top, MarinerSpacing.xs)
            } else {
                mediaGrid(results.items)
                    .padding(.top, MarinerSpacing.xs)
                if let loadMoreError = search.store.loadMoreError {
                    MacLibraryInlineErrorView(message: loadMoreError, retry: loadMore)
                } else if search.store.hasMore {
                    MacLibraryLoadMoreButton(isLoading: search.store.isLoadingMore, action: loadMore)
                        .frame(maxWidth: .infinity)
                        .padding(.top, MarinerSpacing.xs)
                }
            }
        }
    }

    private func filteredEmptyContent(_ results: SearchResponse) -> some View {
        VStack(spacing: layout.density.rowSpacing) {
            if let suggestion = results.suggestion?.trimmedNonEmpty {
                suggestionButton(suggestion)
            }
            MacLibraryMessageView(
                title: filteredEmptyTitle,
                message: strings.search.tabEmptyYetBody
            )
            if let loadMoreError = search.store.loadMoreError {
                MacLibraryInlineErrorView(message: loadMoreError, retry: loadMore)
            } else {
                MacLibraryLoadMoreButton(isLoading: search.store.isLoadingMore, action: loadMore)
            }
        }
    }

    private var filteredEmptyTitle: String {
        activeScope == .all
            ? strings.search.noResultsTitle
            : strings.searchTabEmptyYetTitle(scopeTitle(activeScope))
    }

    private func resultsCount(_ results: SearchResponse) -> Int {
        activeScope == .people ? results.people.count : results.items.count
    }

    private func mediaGrid(_ entries: [LibraryEntry]) -> some View {
        MacLibraryAdaptivePosterGrid(items: entries) { entry in
            MacLibraryPosterButton(
                data: entry.macPosterData(in: strings, locale: locale),
                client: session.client,
                onOpen: { onOpen(MacMediaTarget(entry: entry)) }
            )
        }
    }

    private func suggestionButton(_ suggestion: String) -> some View {
        Button {
            search.query = suggestion
        } label: {
            Text(strings.suggestion(suggestion))
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.accent)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings.suggestion(suggestion))
    }

    private func runSearch() async {
        let trimmed = trimmedQuery
        guard !trimmed.isEmpty else {
            search.store.clear()
            return
        }
        let scope = activeScope
        if search.store.isSettled(query: trimmed, scope: scope) { return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, sessionStore.isCurrent(session.client) else { return }
        await search.store.search(query: trimmed, scope: scope, client: session.client)
    }

    private func retrySearch() {
        guard sessionStore.isCurrent(session.client) else { return }
        let trimmed = trimmedQuery
        let scope = activeScope
        guard !trimmed.isEmpty else { return }
        Task {
            guard sessionStore.isCurrent(session.client) else { return }
            await search.store.search(query: trimmed, scope: scope, client: session.client)
        }
    }

    private func loadMore() {
        guard sessionStore.isCurrent(session.client) else { return }
        let scope = activeScope
        Task {
            guard sessionStore.isCurrent(session.client) else { return }
            await search.store.loadMore(scope: scope, client: session.client)
        }
    }
}

/// Person match row shown in the People scope. When person navigation is
/// allowed it is a focusable button; restricted navigation sets keep the row
/// read-only with no chevron or open action.
private struct MacLibraryPersonRow: View {
    @MarinerStrings private var strings
    let person: Person
    let client: MarinerClient
    var onOpen: (() -> Void)?
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    private var creditCountLabel: String {
        strings.creditCount(person.creditCount)
    }

    var body: some View {
        if let onOpen {
            MacHomeFocusableButton(
                accessibilityLabel: strings.openPerson(person.name),
                action: onOpen
            ) {
                content(showsChevron: true)
            }
            .accessibilityValue(creditCountLabel)
            .help(strings.openPerson(person.name))
        } else {
            content(showsChevron: false)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(person.name), \(creditCountLabel)")
        }
    }

    private func content(showsChevron: Bool) -> some View {
        let rowLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: MarinerSpacing.md))
        return rowLayout {
            Circle()
                .fill(MarinerPalette.surfaceContainerHigh)
                .frame(width: 48, height: 48)
                .overlay {
                    MacArtwork(client: client, path: person.headshotUrl)
                }
                .clipShape(Circle())
                .overlay(
                    Circle().stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(creditCountLabel)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if showsChevron {
                Image(systemName: "chevron.forward")
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .accessibilityHidden(true)
            }
        }
        .padding(layout.density.cardPadding)
        .frame(
            maxWidth: .infinity,
            minHeight: max(44, layout.targets.minimumTargetHeight),
            alignment: .leading
        )
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(
                        layout.chrome.usesSolidChrome ? 0.65 : 0.35
                    ),
                    lineWidth: layout.focus.borderWidth
                )
        )
    }
}
