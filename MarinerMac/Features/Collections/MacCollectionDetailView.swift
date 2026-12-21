import MarinerKit
import SwiftUI

/// Manual collection detail inside the Collections destination. Uses the
/// shared `BrowseStore` collection scope with sort presets, grid/list modes,
/// pagination, per-entry removal and confirmed collection deletion while
/// keeping loaded rows through refresh and page failures.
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
    @State private var browse: BrowseStore
    @State private var collectionsStore = CollectionsStore()
    @State private var viewMode: MacCollectionViewMode = .grid
    @State private var showDeleteConfirm = false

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
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                MacLibrarySortMenu(current: browse.sort) { option in
                    guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else {
                        return
                    }
                    Task {
                        await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                            await browse.setSort(option, client: session.client)
                        }
                    }
                }
                .disabled(browse.isLoading && !browse.hasLoaded)
                MacCollectionViewToggleButton(mode: $viewMode)
            }
        }
        .task {
            await load()
        }
        .onChange(of: refreshRevision) { _, _ in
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
            HStack(alignment: .top, spacing: MarinerSpacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(collectionName)
                        .font(MarinerTypography.screenTitle)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    countRow
                }
                Spacer(minLength: 0)
                MacCollectionIconButton(
                    symbol: "trash",
                    label: strings.collections.delete,
                    isDestructive: true,
                    isEnabled: !collectionsStore.isMutating
                ) {
                    showDeleteConfirm = true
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
            MacLibraryMessageView(
                title: strings.collections.noItemsTitle,
                message: strings.collections.noItemsBody
            )
        case .populated:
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
