import MarinerKit
import SwiftUI

struct SearchView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(HomeStore.self) private var home
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout
    @State private var store = SearchStore()
    @State private var query = ""
    @State private var filter = "all"

    private let filters = ["all", "movie", "tv"]

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
                .marinerContentWidth()
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.search.title)
        .task(id: "\(query)|\(filter)") {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                store.clear()
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await store.search(
                query: trimmed,
                type: filter == "all" ? nil : filter,
                client: client
            )
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: strings.search.placeholder)
    }

    private func filterTitle(_ value: String) -> String {
        switch value {
        case "movie": strings.libraryTypes.movie
        case "tv": strings.libraryTypes.tv
        default: strings.search.all
        }
    }

    @ViewBuilder
    private var content: some View {
        Picker(strings.search.title, selection: $filter) {
            ForEach(filters, id: \.self) { value in
                Text(filterTitle(value)).tag(value)
            }
        }
        .pickerStyle(.segmented)
        .padding(.bottom, MarinerSpacing.md)

        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(spacing: layout.density.rowSpacing) {
                discoveryLink(strings.more.genres, icon: "film.stack", route: .genres)
                discoveryLink(strings.more.people, icon: "person.2", route: .people)
                discoveryLink(strings.more.collections, icon: "rectangle.stack", route: .collections)
                if case let .loaded(feed) = home.state {
                    let entries = feed.featured.filter { entry in
                        switch entry {
                        case .movie: filter == "all" || filter == "movie"
                        case .tv: filter == "all" || filter == "tv"
                        case .music: filter == "all"
                        }
                    }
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
        } else if store.isLoading {
            LoadingStateView(label: strings.common.loading)
        } else if let error = store.errorMessage {
            MarinerMessageView(
                title: strings.search.noResultsTitle,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: {
                    Task {
                        await store.search(
                            query: query,
                            type: filter == "all" ? nil : filter,
                            client: client
                        )
                    }
                }
            )
        } else if let results = store.results {
            if let suggestion = results.suggestion?.trimmedNonEmpty {
                Button {
                    query = suggestion
                } label: {
                    Text(strings.suggestion(suggestion))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.accent)
                }
                .buttonStyle(.plain)
                .padding(.vertical, MarinerSpacing.xs)
            }
            if results.items.isEmpty && results.people.isEmpty {
                MarinerMessageView(
                    title: strings.search.noResultsTitle,
                    message: strings.search.noResultsMessage
                )
            } else {
                if !results.people.isEmpty {
                    Text(strings.search.people)
                        .font(MarinerTypography.sectionTitle)
                        .foregroundStyle(MarinerPalette.textFoam)
                    LazyVStack(spacing: 8) {
                        ForEach(results.people) { person in
                            NavigationLink(value: AppRoute.person(id: person.id, name: person.name)) {
                                PersonRowView(person: person, client: client)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !results.items.isEmpty {
                    resultGrid(results.items).padding(.top, MarinerSpacing.sm)
                }
                if let loadMoreError = store.loadMoreError {
                    Text(loadMoreError)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                }
                if store.hasMore {
                    LoadMoreButton(isLoading: store.isLoadingMore) {
                        Task {
                            await store.loadMore(
                                type: filter == "all" ? nil : filter,
                                client: client
                            )
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                }
            }
        }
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
