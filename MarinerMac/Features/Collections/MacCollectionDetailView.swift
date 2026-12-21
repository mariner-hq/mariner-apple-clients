import MarinerKit
import SwiftUI

/// Manual collection detail inside the Collections destination. Uses the
/// shared `BrowseStore` collection scope with compound sorts, the integrated
/// recursive macOS filter editor, grid/list modes, pagination, per-entry
/// removal and confirmed collection deletion while keeping loaded rows through
/// refresh and page failures.
struct MacCollectionDetailView: View {
    @MarinerStrings private var strings
    let collectionId: String
    let collectionName: String
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    let onBack: () -> Void
    let onDeleted: () -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.macBrowseLibraries) private var environmentLibraries
    @State private var browse: BrowseStore
    @State private var collectionsStore = CollectionsStore()
    @State private var viewMode: MacCollectionViewMode = .grid
    @State private var showDeleteConfirm = false
    @State private var activeFilter = MacBrowseFilterDraft()
    @State private var showFilters = false
    @State private var showSort = false
    @State private var lookup = SmartPlaylistLookupStore()

    init(
        collectionId: String,
        collectionName: String,
        session: SessionStore.Session,
        refreshRevision: UInt64,
        onOpen: @escaping (MacMediaTarget) -> Void,
        onBack: @escaping () -> Void,
        onDeleted: @escaping () -> Void
    ) {
        self.collectionId = collectionId
        self.collectionName = collectionName
        self.session = session
        self.refreshRevision = refreshRevision
        self.onOpen = onOpen
        self.onBack = onBack
        self.onDeleted = onDeleted
        _browse = State(initialValue: BrowseStore(
            scope: .collection(id: collectionId),
            sort: .titleAsc
        ))
    }

    private var presentation: MacLibraryListPresentation {
        MacLibraryListPresentation(
            hasItems: !browse.items.isEmpty,
            hasLoaded: browse.hasLoaded,
            isLoading: browse.isLoading,
            errorMessage: browse.errorMessage
        )
    }

    private var knownLibraries: [MediaLibrary] {
        environmentLibraries
    }

    private var chipLookups: SmartPlaylistLookupNames {
        MacCollectionsPresentation.smartPlaylistLookups(
            genres: lookup.genres,
            libraries: knownLibraries,
            personNames: lookup.personNames,
            strings: strings
        )
    }

    private var filterLookupKey: String {
        "\(activeFilter.genreIDs().joined(separator: ","))|\(activeFilter.personIDs().joined(separator: ","))"
    }

    private var hasActiveFilter: Bool {
        !activeFilter.isEmpty
    }

    private var sortTitle: String {
        MacLibrarySortPresets.title(for: browse.sort, in: strings)
    }

    private var viewToggleButton: some View {
        MacBrowseToolbarButton(
            icon: viewMode == .list ? "square.grid.2x2" : "list.bullet",
            label: viewMode == .list ? strings.browse.gridView : strings.browse.listView
        ) {
            viewMode = viewMode.toggled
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
        .disabled(browse.isLoading && !browse.hasLoaded)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                header
                content
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(collectionName)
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
            await load()
        }
        .task(id: filterLookupKey) {
            await loadFilterLookups()
        }
        .onChange(of: refreshRevision) { _, _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .macCollectionsDidChange)) { _ in
            reload()
        }
        .onChange(of: browse.authExpired) { _, expired in
            if expired {
                MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
            }
        }
        .onChange(of: collectionsStore.authExpired) { _, expired in
            if expired {
                MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
            }
        }
        .onChange(of: lookup.authExpired) { _, expired in
            if expired {
                MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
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
                sorts: browse.sorts,
                defaultSort: .titleAsc
            ) { newSorts in
                applySorts(newSorts)
            }
        }
        .confirmationDialog(
            strings.collections.deleteConfirm,
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(strings.collections.delete, role: .destructive) {
                deleteCollection()
            }
            Button(strings.collections.cancel, role: .cancel) {}
        } message: {
            Text(collectionName)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            MacCollectionBackButton(title: strings.collections.title) {
                onBack()
            }
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    headerTitle
                    deleteButton
                }
            } else {
                HStack(alignment: .top, spacing: MarinerSpacing.md) {
                    headerTitle
                    Spacer(minLength: 0)
                    deleteButton
                }
            }
            if let mutationError = collectionsStore.mutationError {
                Text(mutationError)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
    }

    private var headerTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(collectionName)
                .font(MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            countRow
        }
        .layoutPriority(1)
    }

    private var deleteButton: some View {
        MacCollectionIconButton(
            symbol: "trash",
            label: strings.collections.delete,
            isDestructive: true,
            isEnabled: !collectionsStore.isMutating
        ) {
            showDeleteConfirm = true
        }
    }

    @ViewBuilder
    private var countRow: some View {
        HStack(spacing: MarinerSpacing.sm) {
            if browse.hasLoaded {
                Text(strings.itemCount(browse.total))
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            if browse.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.common.loading)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .loading:
            MacLibraryLoadingView(label: strings.common.loading)
        case let .failed(message):
            MacLibraryMessageView(
                title: strings.browse.couldNotLoad,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: reload
            )
        case .empty:
            if hasActiveFilter {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                    MacBrowseActiveFilterChips(
                        draft: activeFilter,
                        lookups: chipLookups,
                        onRemove: removeChip,
                        onClear: clearFilter
                    )
                    MacLibraryMessageView(
                        title: strings.browse.noMatchesTitle,
                        message: strings.browse.noMatchesBody
                    )
                }
            } else {
                MacLibraryMessageView(
                    title: strings.collections.noItemsTitle,
                    message: strings.collections.noItemsBody
                )
            }
        case .populated:
            if hasActiveFilter {
                MacBrowseActiveFilterChips(
                    draft: activeFilter,
                    lookups: chipLookups,
                    onRemove: removeChip,
                    onClear: clearFilter
                )
            }
            if let errorMessage = browse.errorMessage {
                MacLibraryInlineErrorView(message: errorMessage, retry: reload)
            }
            if viewMode == .list {
                LazyVStack(spacing: MarinerSpacing.sm) {
                    ForEach(browse.items) { entry in
                        MacCollectionEntryRow(
                            data: entry.macPosterData(in: strings, locale: locale),
                            client: session.client,
                            onOpen: { open(entry) }
                        ) {
                            removeButton(entry)
                        }
                    }
                }
            } else {
                LazyVGrid(
                    columns: MacLibraryLayout.posterColumns(layout: layout, typeSize: typeSize),
                    alignment: .leading,
                    spacing: layout.density.gridSpacing
                ) {
                    ForEach(browse.items) { entry in
                        ZStack(alignment: .topTrailing) {
                            MacLibraryPosterButton(
                                data: entry.macPosterData(in: strings, locale: locale),
                                client: session.client,
                                onOpen: { open(entry) }
                            )
                            removeButton(entry)
                                .padding(4)
                        }
                        .frame(maxWidth: 360, alignment: .topLeading)
                    }
                }
            }
            if let loadMoreError = browse.loadMoreError {
                MacLibraryInlineErrorView(message: loadMoreError, retry: loadMore)
            } else if browse.hasMore {
                MacLibraryLoadMoreButton(isLoading: browse.isLoadingMore, action: loadMore)
                    .frame(maxWidth: .infinity)
                    .padding(.top, MarinerSpacing.xs)
            }
        }
    }

    private func removeButton(_ entry: LibraryEntry) -> some View {
        MacCollectionIconButton(
            symbol: "minus.circle.fill",
            label: strings.removeItemLabel(entry.displayTitle),
            isDestructive: true,
            isEnabled: !collectionsStore.isMutating
        ) {
            remove(entry)
        }
        .background(Circle().fill(MarinerPalette.background.opacity(0.85)))
    }

    private func open(_ entry: LibraryEntry) {
        onOpen(MacMediaTarget(entry: entry))
    }

    private func load() async {
        await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
            await browse.load(client: session.client)
        }
    }

    private func reload() {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task { await load() }
    }

    private func loadMore() {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await browse.loadMore(client: session.client)
            }
        }
    }

    private func loadFilterLookups() async {
        await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
            let genreIDs = activeFilter.genreIDs()
            let personIDs = activeFilter.personIDs()
            if !genreIDs.isEmpty, lookup.genres.isEmpty {
                await lookup.loadGenres(client: session.client)
                guard MacCollectionSessionGate.isCurrent(session, in: sessionStore),
                      !Task.isCancelled
                else { return }
            }
            if !personIDs.isEmpty {
                await lookup.loadPersonNames(ids: personIDs, client: session.client)
            }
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
        guard updated.validationIssue() == nil else { return }
        let node = updated.appliedNode
        let previousNode = activeFilter.appliedNode
        activeFilter = updated
        guard node != previousNode else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await browse.setFilterNode(node, client: session.client)
            }
        }
    }

    private func applySorts(_ newSorts: [BrowseSort]) {
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await browse.setSorts(newSorts, client: session.client)
            }
        }
    }

    private func remove(_ entry: LibraryEntry) {
        guard !collectionsStore.isMutating else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                let removed = await collectionsStore.removeItem(
                    collectionId: collectionId,
                    itemId: entry.id,
                    client: session.client
                )
                guard removed,
                      MacCollectionSessionGate.isCurrent(session, in: sessionStore)
                else { return }
                await browse.load(client: session.client)
            }
        }
    }

    private func deleteCollection() {
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                let deleted = await collectionsStore.delete(
                    id: collectionId,
                    client: session.client
                )
                if deleted, MacCollectionSessionGate.isCurrent(session, in: sessionStore) {
                    onDeleted()
                }
            }
        }
    }
}
