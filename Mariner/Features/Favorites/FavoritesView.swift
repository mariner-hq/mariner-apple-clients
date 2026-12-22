import MarinerKit
import SwiftUI

struct FavoritesView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(HomeStore.self) private var home: HomeStore?
    @Environment(DownloadsStore.self) private var downloads: DownloadsStore?
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @AppStorage("mariner.selectedTab") private var selectedTab = 0
    @State private var store = FavoritesStore()
    @State private var chipLookup = SmartPlaylistLookupStore()
    @State private var showFilters = false
    @State private var showSort = false

    private var presentation: ListStatePresentation {
        ListStatePresentation(
            hasItems: !store.items.isEmpty,
            hasLoaded: store.hasLoaded,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage
        )
    }

    private var loadedLibraries: [MediaLibrary] {
        guard case let .loaded(feed) = home?.state else { return [] }
        return feed.libraries
    }

    private var libraryNames: [String: String] {
        var names: [String: String] = [:]
        for library in loadedLibraries {
            names[library.id] = library.name
        }
        return names
    }

    private var genreNames: [String: String] {
        var names: [String: String] = [:]
        for genre in chipLookup.genres { names[genre.id] = strings.genreName(genre) }
        return names
    }

    private var chipLookupKey: String {
        (store.filter.genres + ["|"] + store.filter.people).joined(separator: ",")
    }

    private var offlineValidationKey: String? {
        guard let downloads else { return nil }
        let tokens = store.items.compactMap { item -> String? in
            guard item.missingSince != nil,
                  let token = downloads.localCopyToken(for: item.id)
            else { return nil }
            return "\(item.id)|\(token)"
        }.sorted()
        return tokens.isEmpty ? nil : tokens.joined(separator: ";")
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: presentation.isStandaloneState) {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
                .marinerContentWidth()
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.favorites.title)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                filterButton
                sortButton
            }
        }
        .task { await store.load(client: client) }
        .task { await downloads?.restoreLocalCopies() }
        .task(id: chipLookupKey) {
            guard !store.filter.genres.isEmpty || !store.filter.people.isEmpty else { return }
            if !store.filter.genres.isEmpty, chipLookup.genres.isEmpty {
                await chipLookup.loadGenres(client: client)
            }
            await chipLookup.loadPersonNames(ids: store.filter.people, client: client)
        }
        .task(id: offlineValidationKey) {
            guard offlineValidationKey != nil else { return }
            await validateMissingLocalCopies()
        }
        .sheet(isPresented: $showFilters) {
            BrowseFilterSheet(filter: store.filter, client: client) { newFilter in
                Task { await store.setFilter(newFilter, client: client) }
            }
        }
        .sheet(isPresented: $showSort) {
            BrowseSortSheet(sorts: store.sorts, defaultSort: .addedDesc) { newSorts in
                Task { await store.setSorts(newSorts, client: client) }
            }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .onChange(of: chipLookup.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    private var filterButton: some View {
        let count = store.appliedFilterCount
        let active = !store.filter.isEmpty
        return Button {
            showFilters = true
        } label: {
            Image(systemName: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .frame(minWidth: 44, minHeight: 44)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text("\(count)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(MarinerPalette.onPrimary)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Capsule().fill(MarinerPalette.accent))
                            .offset(x: 4, y: -3)
                            .accessibilityHidden(true)
                    }
                }
        }
        .accessibilityLabel(strings.browse.filters)
        .accessibilityValue(count > 0 ? strings.appliedFilterCount(count) : "")
    }

    private var sortButton: some View {
        Button {
            showSort = true
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(strings.browse.sortTitles)
        .accessibilityValue(store.sort.field.label(in: strings))
        .disabled(store.isLoading)
    }

    private func libraryType(for item: MediaItem) -> String? {
        loadedLibraries.first(where: { $0.id == item.libraryId })?.type
    }

    private func localDownloadID(for item: MediaItem) -> String? {
        guard item.missingSince != nil else { return nil }
        return downloads?.playableLocalDownloadID(for: item.id)
    }

    private func validateMissingLocalCopies() async {
        guard let downloads else { return }
        let ids = Set(store.items.compactMap { item -> String? in
            guard item.missingSince != nil,
                  downloads.localCopyToken(for: item.id) != nil
            else { return nil }
            return item.id
        }).sorted()
        for id in ids {
            guard !Task.isCancelled else { return }
            await downloads.validatePlaybackIfNeeded(for: id)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .loading:
            LoadingStateView(label: strings.common.loading)
        case let .failed(error):
            MarinerMessageView(
                title: strings.favorites.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        case .empty:
            emptyContent
        case .populated:
            populatedContent
        }
    }

    @ViewBuilder
    private var emptyContent: some View {
        if store.filter.isEmpty {
            MarinerMessageView(
                title: strings.favorites.emptyTitle,
                message: strings.favorites.emptyMessage,
                actionTitle: strings.favorites.emptyAction,
                action: { selectedTab = 1 }
            )
        } else {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                filterChips
                MarinerMessageView(
                    title: strings.favorites.noMatchesTitle,
                    message: strings.favorites.noMatchesBody
                )
            }
        }
    }

    private var filterChips: some View {
        ActiveFilterChipRow(
            filter: store.filter,
            libraryNames: libraryNames,
            genreNames: genreNames,
            personNames: chipLookup.personNames,
            onRemove: { field, op in
                let updated = store.filter.removingClause(field: field, op: op)
                Task { await store.setFilter(updated, client: client) }
            },
            onClear: {
                Task { await store.setFilter(BrowseFilter(), client: client) }
            }
        )
    }

    @ViewBuilder
    private var populatedContent: some View {
        if let error = store.errorMessage {
            MarinerInlineErrorView(message: error) {
                Task { await store.load(client: client) }
            }
        }
        filterChips
        LazyVGrid(
            columns: layout.posterColumns(at: typeSize),
            alignment: .leading,
            spacing: layout.density.gridSpacing
        ) {
            ForEach(store.items) { item in
                let localID = localDownloadID(for: item)
                let actionEligibility = item.cardActionEligibility(
                    libraryType: libraryType(for: item),
                    hasLocalCopy: localID != nil
                )
                ZStack(alignment: .topTrailing) {
                    ArtworkLink(value: AppRoute(item: item)) {
                        PosterCardView(data: item.posterCardData(locale: locale), client: client)
                    }
                    .buttonStyle(.plain)
                    if actionEligibility.hasActions {
                        ItemActionMenu(
                            subject: .item(item),
                            eligibility: actionEligibility,
                            localDownloadID: localID,
                            client: client
                        )
                        .padding(4)
                    }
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
