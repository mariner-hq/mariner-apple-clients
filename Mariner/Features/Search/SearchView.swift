import MarinerKit
import SwiftUI
import UIKit

struct SearchView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(HomeStore.self) private var home
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout
    @State private var store = SearchStore()
    @State private var query = ""
    @State private var scope: SearchScope = .all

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

    private var resultCountAnnouncement: String? {
        guard let count = presentation.resultCount(in: scope) else { return nil }
        return strings.searchResultCount(count)
    }

    var body: some View {
        VStack(spacing: 0) {
            filterSelector
            MarinerStateScrollView(isStandaloneState: presentation.isStandaloneState) {
                content
                    .padding(.horizontal, layout.density.screenMargin)
                    .padding(.bottom, 32)
                    .marinerContentWidth()
            }
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.search.title)
        .task(id: "\(query)|\(scope.rawValue)") {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                store.clear()
                return
            }
            // Returning from a pushed detail keeps query, scope, settled
            // results and scroll position without starting a refresh.
            if store.isSettled(query: trimmed, scope: scope) { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await store.search(query: trimmed, scope: scope, client: client)
        }
        .onChange(of: resultCountAnnouncement) { _, announcement in
            guard let announcement else { return }
            UIAccessibility.post(notification: .announcement, argument: announcement)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: strings.search.placeholder)
    }

    /// Compact chips scroll horizontally for long translations; at
    /// accessibility text sizes a menu keeps every option readable without
    /// clipping or fixed-width segments.
    @ViewBuilder
    private var filterSelector: some View {
        Group {
            if typeSize.isAccessibilitySize {
                filterMenu
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: MarinerSpacing.sm) {
                        ForEach(SearchScope.allCases) { option in
                            filterChip(option)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, MarinerSpacing.sm)
        .padding(.bottom, MarinerSpacing.md)
        .marinerContentWidth()
    }

    private func filterChip(_ option: SearchScope) -> some View {
        let selected = scope == option
        return Button {
            scope = option
        } label: {
            Text(filterTitle(option))
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, MarinerSpacing.lg)
                .frame(minHeight: 44)
                .background(
                    Capsule().fill(selected ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh)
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
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var filterMenu: some View {
        Menu {
            ForEach(SearchScope.allCases) { option in
                Button {
                    scope = option
                } label: {
                    if scope == option {
                        Label(filterTitle(option), systemImage: "checkmark")
                    } else {
                        Text(filterTitle(option))
                    }
                }
            }
        } label: {
            HStack(spacing: MarinerSpacing.sm) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .accessibilityHidden(true)
                Text(filterTitle(scope))
                    .font(MarinerTypography.bodySemibold)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(MarinerTypography.captionSemibold)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(MarinerPalette.textFoam)
            .padding(.horizontal, layout.density.cardPadding)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainerHigh)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.6), lineWidth: layout.focus.borderWidth)
            )
        }
        .accessibilityLabel(filterTitle(scope))
    }

    private func filterTitle(_ option: SearchScope) -> String {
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
            LoadingStateView(label: strings.common.loading)
        case let .failed(error):
            MarinerMessageView(
                title: strings.search.title,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await retrySearch() } }
            )
        case let .empty(results):
            VStack(spacing: layout.density.rowSpacing) {
                if let suggestion = results.suggestion?.trimmedNonEmpty {
                    suggestionButton(suggestion)
                }
                MarinerMessageView(
                    title: strings.search.noResultsTitle,
                    message: strings.search.noResultsMessage
                )
            }
        case let .tabEmpty(results, tabScope):
            VStack(spacing: layout.density.rowSpacing) {
                if let suggestion = results.suggestion?.trimmedNonEmpty {
                    suggestionButton(suggestion)
                }
                MarinerMessageView(
                    title: strings.searchTabEmptyTitle(filterTitle(tabScope)),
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
                MarinerMessageView(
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
        VStack(spacing: layout.density.rowSpacing) {
            discoveryLink(strings.more.genres, icon: "film.stack", route: .genres)
            discoveryLink(strings.more.people, icon: "person.2", route: .people)
            discoveryLink(strings.more.collections, icon: "rectangle.stack", route: .collections)
            if case let .loaded(feed) = home.state {
                let entries = feed.featured.filter { scope.includes($0) }
                if !entries.isEmpty {
                    Text(strings.home.featured)
                        .font(MarinerTypography.itemTitle)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .accessibilityAddTraits(.isHeader)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, MarinerSpacing.lg)
                    resultGrid(entries)
                }
            }
        }
    }

    @ViewBuilder
    private func resultsContent(_ results: SearchResponse) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let suggestion = results.suggestion?.trimmedNonEmpty {
                suggestionButton(suggestion)
            }
            if let errorMessage = store.errorMessage {
                MarinerInlineErrorView(message: errorMessage) {
                    Task { await retrySearch() }
                }
            }
            let count = resultsCount(results)
            Text(strings.searchResultCount(count))
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
            if scope == .people {
                LazyVStack(spacing: 8) {
                    ForEach(results.people) { person in
                        NavigationLink(value: AppRoute.person(id: person.id, name: person.name)) {
                            PersonRowView(person: person, client: client)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                resultGrid(results.items).padding(.top, MarinerSpacing.sm)
                if let loadMoreError = store.loadMoreError {
                    MarinerInlineErrorView(message: loadMoreError) {
                        Task { await loadMore() }
                    }
                } else if store.hasMore {
                    LoadMoreButton(isLoading: store.isLoadingMore) {
                        Task { await loadMore() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                }
            }
        }
    }

    @ViewBuilder
    private func filteredEmptyContent(_ results: SearchResponse) -> some View {
        VStack(spacing: layout.density.rowSpacing) {
            if let suggestion = results.suggestion?.trimmedNonEmpty {
                suggestionButton(suggestion)
            }
            MarinerMessageView(
                title: filteredEmptyTitle,
                message: strings.search.tabEmptyYetBody
            )
            if let loadMoreError = store.loadMoreError {
                MarinerInlineErrorView(message: loadMoreError) {
                    Task { await loadMore() }
                }
            } else {
                LoadMoreButton(isLoading: store.isLoadingMore) {
                    Task { await loadMore() }
                }
            }
        }
    }

    private var filteredEmptyTitle: String {
        scope == .all ? strings.search.noResultsTitle : strings.searchTabEmptyYetTitle(filterTitle(scope))
    }

    private func resultsCount(_ results: SearchResponse) -> Int {
        scope == .people ? results.people.count : results.items.count
    }

    private func suggestionButton(_ suggestion: String) -> some View {
        Button {
            query = suggestion
        } label: {
            Text(strings.suggestion(suggestion))
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.accent)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func retrySearch() async {
        await store.search(query: trimmedQuery, scope: scope, client: client)
    }

    private func loadMore() async {
        await store.loadMore(scope: scope, client: client)
    }

    private func resultGrid(_ entries: [LibraryEntry]) -> some View {
        LazyVGrid(columns: layout.posterColumns(at: typeSize), alignment: .leading, spacing: layout.density.gridSpacing) {
            ForEach(entries) { entry in
                ArtworkLink(value: AppRoute(entry: entry)) {
                    PosterCardView(data: entry.posterCardData(in: strings), client: client)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func discoveryLink(_ title: String, icon: String, route: AppRoute) -> some View {
        NavigationLink(value: route) {
            DestinationRow(title: title, icon: icon)
        }
        .buttonStyle(.plain)
    }
}

/// Reusable person row used by the people directory and search people hits.
struct PersonRowView: View {
    @MarinerStrings private var strings
    let person: Person
    let client: MarinerClient

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(
                path: person.headshotUrl,
                client: client,
                placeholder: .initials(MediaFormatting.initials(for: person.name))
            )
            .frame(width: 48, height: 48)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(1)
                Text(strings.creditCount(person.creditCount))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .padding(MarinerSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}
