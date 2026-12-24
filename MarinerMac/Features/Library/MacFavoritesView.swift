import MarinerKit
import SwiftUI

/// Keep the revision above navigation so a confirmed edit reaches a
/// covered favorites list on return, including edits from another window.
struct FavoriteChanges: ViewModifier {
    let client: MarinerClient
    @State private var revision: UInt64 = 0

    static func publish(for client: MarinerClient) {
        NotificationCenter.default.post(
            name: .homeFeedDidChange,
            object: client.cacheNamespace.uuidString,
            userInfo: ["favoriteChanged": true]
        )
    }

    func body(content: Content) -> some View {
        content
            .environment(\.favoritesRevision, revision)
            .onReceive(NotificationCenter.default.publisher(for: .homeFeedDidChange)) { note in
                guard note.userInfo?["favoriteChanged"] as? Bool == true,
                      note.object as? String == client.cacheNamespace.uuidString else { return }
                revision &+= 1
            }
    }
}

extension EnvironmentValues {
    @Entry var favoritesRevision: UInt64 = 0
}

/// Paginated favorites grid or list with the same adaptive toolbar, compound
/// sort editor, recursive filter sheet, active chips, pagination retry and
/// empty-state action as the browse surfaces.
struct MacFavoritesView: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    let onBrowseLibraries: () -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.macBrowseLibraries) private var environmentLibraries
    @Environment(\.favoritesRevision) private var favoritesRevision
    @State private var loadedRevision: UInt64?
    @State private var store = FavoritesStore()
    @State private var activeFilter = MacBrowseFilterDraft()
    @State private var isListView = false
    @State private var showFilters = false
    @State private var showSort = false
    @State private var lookup = SmartPlaylistLookupStore()

    init(
        session: SessionStore.Session,
        refreshRevision: UInt64,
        onOpen: @escaping (MacMediaTarget) -> Void,
        onBrowseLibraries: @escaping () -> Void
    ) {
        self.session = session
        self.refreshRevision = refreshRevision
        self.onOpen = onOpen
        self.onBrowseLibraries = onBrowseLibraries
    }

    private var presentation: MacLibraryListPresentation {
        MacLibraryListPresentation(
            hasItems: !store.items.isEmpty,
            hasLoaded: store.hasLoaded,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage
        )
    }

    private var knownLibraries: [MediaLibrary] {
        environmentLibraries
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

    var body: some View {
        Group {
            switch presentation {
            case .loading:
                ScrollView {
                    MacLibraryLoadingView(label: strings.common.loading)
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.favorites.couldNotLoad,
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
        .navigationTitle(strings.favorites.title)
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
        .task(id: favoritesRevision) {
            guard sessionStore.isCurrent(session.client) else { return }
            let revision = favoritesRevision
            if loadedRevision == nil { loadedRevision = revision }
            if loadedRevision != revision {
                await store.load(client: session.client)
            } else {
                await store.loadIfNeeded(client: session.client)
            }
            if !Task.isCancelled, store.hasLoaded, store.errorMessage == nil {
                loadedRevision = revision
            }
        }
        .task(id: filterLookupKey) {
            await loadFilterLookups()
        }
        .onChange(of: refreshRevision) { _, _ in
            reload()
        }
        .onChange(of: store.authExpired, initial: true) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
        .onChange(of: lookup.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
        .sheet(isPresented: $showFilters) {
            MacBrowseFilterSheet(
                draft: activeFilter,
                client: session.client,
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
                defaultSort: .addedDesc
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
                        onRemove: removeChip,
                        onClear: clearFilter
                    )
                    MacLibraryMessageView(
                        title: strings.favorites.noMatchesTitle,
                        message: strings.favorites.noMatchesBody
                    )
                } else {
                    MacLibraryMessageView(
                        title: strings.favorites.emptyTitle,
                        message: strings.favorites.emptyMessage,
                        actionTitle: strings.favorites.emptyAction,
                        action: onBrowseLibraries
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

    private var populatedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                HStack(spacing: MarinerSpacing.sm) {
                    Text(strings.titlesCount(store.total))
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
                        onRemove: removeChip,
                        onClear: clearFilter
                    )
                }

                if let errorMessage = store.errorMessage {
                    MacLibraryInlineErrorView(message: errorMessage, retry: reload)
                }

                MacBrowseResultsView(
                    items: store.items,
                    isListView: isListView,
                    client: session.client,
                    onOpen: onOpen,
                    pagination: .init(state: store.pageFooter, load: loadMore)
                )
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .macBrowseKeyboardScrolling()
        .scrollIndicators(.automatic)
    }

    private func loadFilterLookups() async {
        guard sessionStore.isCurrent(session.client) else { return }
        let genreIDs = activeFilter.genreIDs()
        let personIDs = activeFilter.personIDs()
        if !genreIDs.isEmpty, lookup.genres.isEmpty {
            await lookup.loadGenres(client: session.client)
            guard sessionStore.isCurrent(session.client), !Task.isCancelled else { return }
        }
        if !personIDs.isEmpty {
            await lookup.loadPersonNames(ids: personIDs, client: session.client)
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
        guard sessionStore.isCurrent(session.client) else { return }
        guard updated.validationIssue() == nil else { return }
        let node = updated.appliedNode
        let previousNode = activeFilter.appliedNode
        activeFilter = updated
        guard node != previousNode else { return }
        let client = session.client
        Task {
            guard sessionStore.isCurrent(client) else { return }
            await store.setFilterNode(node, client: client)
        }
    }

    private func applySorts(_ newSorts: [BrowseSort]) {
        guard sessionStore.isCurrent(session.client) else { return }
        let client = session.client
        Task {
            guard sessionStore.isCurrent(client) else { return }
            await store.setSorts(newSorts, client: client)
        }
    }

    private func reload() {
        guard sessionStore.isCurrent(session.client) else { return }
        let client = session.client
        Task {
            guard sessionStore.isCurrent(client) else { return }
            await store.load(client: client)
        }
    }

    private func loadMore() {
        guard sessionStore.isCurrent(session.client) else { return }
        let client = session.client
        Task {
            guard sessionStore.isCurrent(client) else { return }
            await store.loadMore(client: client)
        }
    }
}
