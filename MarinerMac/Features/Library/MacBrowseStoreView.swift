import MarinerKit
import SwiftUI

/// Adaptive browse grid or list backed by the shared `BrowseStore`: first
/// page, compound sort changes, recursive filter trees, cursor or offset
/// pagination, refresh retry and session-fenced unauthorized handling. Used by
/// the Movies/TV sections and library pages.
struct MacBrowseStoreView: View {
    @MarinerStrings private var strings
    let surface: MacBrowseSurface
    let client: MarinerClient
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.macBrowseLibraries) private var environmentLibraries
    @State private var store: BrowseStore
    @State private var activeFilter = MacBrowseFilterDraft()
    @State private var isListView = false
    @State private var showFilters = false
    @State private var showSort = false
    @State private var lookup = SmartPlaylistLookupStore()

    init(
        surface: MacBrowseSurface,
        client: MarinerClient,
        session: SessionStore.Session,
        refreshRevision: UInt64,
        onOpen: @escaping (MacMediaTarget) -> Void
    ) {
        self.surface = surface
        self.client = client
        self.session = session
        self.refreshRevision = refreshRevision
        self.onOpen = onOpen
        _store = State(initialValue: surface.makeStore())
    }

    private var presentation: MacLibraryListPresentation {
        MacLibraryListPresentation(
            hasItems: !store.items.isEmpty,
            hasLoaded: store.hasLoaded,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage
        )
    }

    private var rows: [MacBrowseRowModel] {
        store.items.map { $0.macBrowseRow(in: strings, locale: locale) }
    }

    private var knownLibraries: [MediaLibrary] {
        var list = environmentLibraries
        if case let .library(library) = surface,
           !list.contains(where: { $0.id == library.id }) {
            list.append(library)
        }
        return list
    }

    private var chipLookups: SmartPlaylistLookupNames {
        var genreNames: [String: String] = [:]
        for genre in lookup.genres {
            genreNames[genre.id] = strings.genreName(genre)
        }
        var libraryNames: [String: String] = [:]
        for library in knownLibraries {
            libraryNames[library.id] = library.name
        }
        return SmartPlaylistLookupNames(
            genreNames: genreNames,
            libraryNames: libraryNames,
            personNames: lookup.personNames
        )
    }

    private var filterLookupKey: String {
        let genres = activeFilter.genreIDs().joined(separator: ",")
        let people = activeFilter.personIDs().joined(separator: ",")
        return "\(genres)|\(people)"
    }

    private var hasActiveFilter: Bool { !activeFilter.isEmpty }

    private var sortTitle: String {
        MacLibrarySortPresets.title(for: store.sort, in: strings)
    }

    private var viewToggleButton: some View {
        MacBrowseToolbarButton(
            icon: isListView ? "square.grid.2x2" : "list.bullet",
            label: isListView ? strings.browse.gridView : strings.browse.listView
        ) {
            isListView.toggle()
        }
    }

    private var filterButton: some View {
        MacBrowseToolbarButton(
            icon: hasActiveFilter
                ? "line.3.horizontal.decrease.circle.fill"
                : "line.3.horizontal.decrease.circle",
            label: strings.browse.filters,
            value: activeFilter.appliedCount > 0
                ? strings.appliedFilterCount(activeFilter.appliedCount)
                : "",
            badgeCount: activeFilter.appliedCount
        ) {
            showFilters = true
        }
    }

    private var sortButton: some View {
        MacBrowseToolbarButton(
            icon: "arrow.up.arrow.down",
            label: strings.browse.sortTitles,
            value: sortTitle
        ) {
            showSort = true
        }
        .disabled(store.isLoading && !store.hasLoaded)
    }

    var body: some View {
        Group {
            switch presentation {
            case .loading:
                ScrollView {
                    MacLibraryLoadingView(label: strings.loadingLibrary(surface.title(in: strings)))
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.browse.couldNotLoad,
                        message: message,
                        actionTitle: strings.common.tryAgain,
                        action: reload
                    )
                }
            case .empty:
                emptyContent
            case .populated:
                populatedContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(surface.title(in: strings))
        .macPrimaryToolbar {
            if MacToolbarLayoutPolicy.reversesOrder(layoutDirection: layoutDirection) {
                sortButton
                filterButton
                viewToggleButton
            } else {
                viewToggleButton
                filterButton
                sortButton
            }
        }
        .task {
            guard sessionStore.isCurrent(client) else { return }
            await store.load(client: client)
        }
        .task(id: filterLookupKey) {
            await loadFilterLookups()
        }
        .onChange(of: refreshRevision) { _, _ in
            reload()
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(client) {
                sessionStore.handleUnauthorized(for: client)
            }
        }
        .onChange(of: lookup.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(client) {
                sessionStore.handleUnauthorized(for: client)
            }
        }
        .sheet(isPresented: $showFilters) {
            MacBrowseFilterSheet(
                draft: activeFilter,
                section: surface.section,
                baseFilter: surface.baseFilter,
                client: client,
                libraries: knownLibraries,
                onApply: { updated in
                    applyFilter(updated)
                }
            )
            .environment(sessionStore)
        }
        .sheet(isPresented: $showSort) {
            MacBrowseSortSheet(
                sorts: store.sorts,
                defaultSort: surface.initialSort
            ) { newSorts in
                applySorts(newSorts)
            }
        }
    }

    @ViewBuilder
    private var emptyContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                if hasActiveFilter {
                    MacBrowseActiveFilterChips(
                        draft: activeFilter,
                        lookups: chipLookups,
                        hidesKind: surface.section != nil,
                        onRemove: removeChip,
                        onClear: clearFilter
                    )
                    MacLibraryMessageView(
                        title: strings.browse.noMatchesTitle,
                        message: strings.browse.noMatchesBody
                    )
                } else {
                    MacLibraryMessageView(
                        title: strings.browse.nothingTitle,
                        message: strings.browse.nothingMessage
                    )
                }
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.automatic)
    }

    private var populatedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                HStack(spacing: MarinerSpacing.sm) {
                    Text(countLabel)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if store.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(MarinerPalette.accent)
                            .accessibilityLabel(strings.common.loading)
                    }
                }

                if hasActiveFilter {
                    MacBrowseActiveFilterChips(
                        draft: activeFilter,
                        lookups: chipLookups,
                        hidesKind: surface.section != nil,
                        onRemove: removeChip,
                        onClear: clearFilter
                    )
                }

                if let errorMessage = store.errorMessage {
                    MacLibraryInlineErrorView(message: errorMessage, retry: reload)
                }

                MacBrowseResultsView(
                    rows: rows,
                    isListView: isListView,
                    client: client,
                    onOpen: onOpen
                )

                if let loadMoreError = store.loadMoreError {
                    MacLibraryInlineErrorView(message: loadMoreError, retry: loadMore)
                } else if store.hasMore {
                    MacLibraryLoadMoreButton(isLoading: store.isLoadingMore, action: loadMore)
                        .frame(maxWidth: .infinity)
                        .padding(.top, MarinerSpacing.xs)
                }
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.automatic)
    }

    private var countLabel: String {
        switch surface.countStyle {
        case .items: strings.titlesCount(store.total)
        case .shows: strings.showCount(store.total)
        }
    }

    private func loadFilterLookups() async {
        guard sessionStore.isCurrent(client) else { return }
        let genreIDs = activeFilter.genreIDs()
        let personIDs = activeFilter.personIDs()
        if !genreIDs.isEmpty, lookup.genres.isEmpty {
            await lookup.loadGenres(client: client)
            guard sessionStore.isCurrent(client), !Task.isCancelled else { return }
        }
        if !personIDs.isEmpty {
            await lookup.loadPersonNames(ids: personIDs, client: client)
        }
    }

    private func removeChip(_ id: UUID) {
        var updated = activeFilter
        guard updated.removeNode(id: id) else { return }
        applyFilter(updated)
    }

    private func clearFilter() {
        applyFilter(MacBrowseFilterDraft())
    }

    private func applyFilter(_ updated: MacBrowseFilterDraft) {
        guard sessionStore.isCurrent(client) else { return }
        guard updated.validationIssue(including: surface.baseFilter) == nil else { return }
        let node = updated.appliedNode
        let previousNode = activeFilter.appliedNode
        activeFilter = updated
        guard node != previousNode else { return }
        let currentStore = store
        Task {
            guard sessionStore.isCurrent(client) else { return }
            await currentStore.setFilterNode(node, client: client)
        }
    }

    private func applySorts(_ newSorts: [BrowseSort]) {
        guard sessionStore.isCurrent(client) else { return }
        let currentStore = store
        Task {
            guard sessionStore.isCurrent(client) else { return }
            await currentStore.setSorts(newSorts, client: client)
        }
    }

    private func reload() {
        guard sessionStore.isCurrent(client) else { return }
        let currentStore = store
        Task {
            guard sessionStore.isCurrent(client) else { return }
            await currentStore.load(client: client)
        }
    }

    private func loadMore() {
        guard sessionStore.isCurrent(client) else { return }
        let currentStore = store
        Task {
            guard sessionStore.isCurrent(client) else { return }
            await currentStore.loadMore(client: client)
        }
    }
}
