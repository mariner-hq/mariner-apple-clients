import MarinerKit
import SwiftUI

/// Global search presented from the shell toolbar or Cmd-K. Uses the shared
/// `SearchStore` for debounced requests, scope tabs, suggestions, pagination
/// and stale-response fencing. Media results open read-only detail pages;
/// matched people are shown as read-only rows because person detail is not
/// part of this milestone.
struct MacSearchView: View {
    @MarinerStrings private var strings
    let home: HomeStore
    let session: SessionStore.Session
    let onOpen: (MacMediaTarget) -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @State private var store = SearchStore()
    @State private var query = ""
    @State private var scope: SearchScope = .all
    @FocusState private var isQueryFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var presentation: SearchPresentation {
        SearchPresentation(
            hasQuery: !trimmedQuery.isEmpty,
            scope: scope,
            isCurrent: store.matches(query: trimmedQuery, scope: scope),
            results: store.results,
            errorMessage: store.errorMessage,
            hasMore: store.hasMore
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
        .task(id: "\(query)|\(scope.rawValue)") {
            await runSearch()
        }
        .task {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            isQueryFocused = true
        }
        .onChange(of: store.authExpired) { _, expired in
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
            TextField(strings.search.placeholder, text: $query)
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
                ForEach(SearchScope.allCases) { option in
                    scopeChip(option)
                }
            }
            .padding(.vertical, 2)
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, MarinerSpacing.md)
    }

    private func scopeChip(_ option: SearchScope) -> some View {
        let selected = scope == option
        return Button {
            scope = option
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
                    action: { scope = .all }
                )
            }
        case let .filteredEmptyYet(results):
            filteredEmptyContent(results)
        case let .peopleOnly(results):
            VStack(spacing: layout.density.rowSpacing) {
                if let suggestion = results.suggestion?.trimmedNonEmpty {
                    suggestionButton(suggestion)
                }
                MacLibraryMessageView(
                    title: strings.search.noMediaFoundTitle,
                    message: strings.searchPeopleMatched(results.people.count),
                    actionTitle: strings.search.viewPeople,
                    action: { scope = .people }
                )
            }
        case let .results(results):
            resultsContent(results)
        }
    }

    @ViewBuilder
    private var discoveryContent: some View {
        let featured: [LibraryEntry] = {
            guard case let .loaded(feed) = home.state else { return [] }
            return feed.videoFeed.featured.filter { scope.includes($0) }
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
            if let errorMessage = store.errorMessage {
                MacLibraryInlineErrorView(message: errorMessage, retry: retrySearch)
            }
            Text(strings.searchResultCount(resultsCount(results)))
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
            if scope == .people {
                LazyVStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    ForEach(results.people) { person in
                        MacLibraryPersonRow(person: person, client: session.client)
                    }
                }
                .padding(.top, MarinerSpacing.xs)
            } else {
                mediaGrid(results.items)
                    .padding(.top, MarinerSpacing.xs)
                if let loadMoreError = store.loadMoreError {
                    MacLibraryInlineErrorView(message: loadMoreError, retry: loadMore)
                } else if store.hasMore {
                    MacLibraryLoadMoreButton(isLoading: store.isLoadingMore, action: loadMore)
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
            if let loadMoreError = store.loadMoreError {
                MacLibraryInlineErrorView(message: loadMoreError, retry: loadMore)
            } else {
                MacLibraryLoadMoreButton(isLoading: store.isLoadingMore, action: loadMore)
            }
        }
    }

    private var filteredEmptyTitle: String {
        scope == .all
            ? strings.search.noResultsTitle
            : strings.searchTabEmptyYetTitle(scopeTitle(scope))
    }

    private func resultsCount(_ results: SearchResponse) -> Int {
        scope == .people ? results.people.count : results.items.count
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
            query = suggestion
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
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            store.clear()
            return
        }
        if store.isSettled(query: trimmed, scope: scope) { return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, sessionStore.isCurrent(session.client) else { return }
        await store.search(query: trimmed, scope: scope, client: session.client)
    }

    private func retrySearch() {
        guard sessionStore.isCurrent(session.client) else { return }
        let trimmed = trimmedQuery
        guard !trimmed.isEmpty else { return }
        Task {
            await store.search(query: trimmed, scope: scope, client: session.client)
        }
    }

    private func loadMore() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.loadMore(scope: scope, client: session.client)
        }
    }
}

/// Read-only person match row shown in the People scope.
private struct MacLibraryPersonRow: View {
    @MarinerStrings private var strings
    let person: Person
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let rowLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: MarinerSpacing.md))
        rowLayout {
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
                Text(strings.creditCount(person.creditCount))
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(person.name), \(strings.creditCount(person.creditCount))")
    }
}
