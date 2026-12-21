import MarinerKit
import SwiftUI

/// Combined manual collection and smart playlist overview. Loads both shared
/// Kit stores, sorts and switches view modes client-side, creates and renames
/// collections, opens smart playlist editing and confirms deletions.
struct MacCollectionsOverviewView: View {
    @MarinerStrings private var strings
    let home: HomeStore
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onSelect: (CollectionOverviewItem) -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var collectionsStore = CollectionsStore()
    @State private var playlistsStore = SmartPlaylistsStore()
    @State private var sort = CollectionOverviewSort.defaultSort
    @State private var viewMode: MacCollectionViewMode = .grid
    @State private var isCreatingCollection = false
    @State private var renamingCollection: CollectionSummary?
    @State private var editorTarget: MacPlaylistEditorTarget?
    @State private var deleteCollectionTarget: CollectionSummary?
    @State private var deletePlaylistTarget: SmartPlaylist?

    private var model: MacCollectionsOverviewModel {
        MacCollectionsOverviewModel(
            collections: collectionsStore.collections,
            playlists: playlistsStore.playlists,
            collectionsLoaded: collectionsStore.hasLoaded,
            playlistsLoaded: playlistsStore.hasLoaded,
            collectionsLoading: collectionsStore.isLoading,
            playlistsLoading: playlistsStore.isLoading,
            collectionsError: collectionsStore.errorMessage,
            playlistsError: playlistsStore.errorMessage,
            collectionsMutationError: collectionsStore.mutationError,
            playlistsMutationError: playlistsStore.mutationError,
            sort: sort
        )
    }

    var body: some View {
        Group {
            switch model.presentation {
            case .loading:
                ScrollView {
                    MacLibraryLoadingView(label: strings.common.loading)
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.collections.couldNotLoad,
                        message: message,
                        actionTitle: strings.common.tryAgain,
                        action: { reload() }
                    )
                }
            case .empty:
                emptyState
            case .populated:
                populatedContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(strings.collections.title)
        .macPrimaryToolbar {
            if !model.orderedCards.isEmpty {
                if MacToolbarLayoutPolicy.reversesOrder(layoutDirection: layoutDirection) {
                    MacCollectionViewToggleButton(mode: $viewMode)
                    MacCollectionOverviewSortMenu(sort: $sort)
                } else {
                    MacCollectionOverviewSortMenu(sort: $sort)
                    MacCollectionViewToggleButton(mode: $viewMode)
                }
            }
        }
        .task {
            await reloadAll()
        }
        .onChange(of: refreshRevision) { _, _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .macCollectionsDidChange)) { _ in
            reload()
        }
        .onChange(of: collectionsStore.authExpired) { _, expired in
            if expired {
                MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
            }
        }
        .onChange(of: playlistsStore.authExpired) { _, expired in
            if expired {
                MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
            }
        }
        .sheet(isPresented: $isCreatingCollection) {
            MacCollectionNameSheet(
                title: strings.collections.new,
                initialName: "",
                confirmTitle: strings.collections.create
            ) { name in
                createCollection(named: name)
            }
        }
        .sheet(item: $renamingCollection) { collection in
            MacCollectionNameSheet(
                title: strings.collections.rename,
                initialName: collection.name,
                confirmTitle: strings.collections.save
            ) { name in
                renameCollection(collection, to: name)
            }
        }
        .sheet(item: $editorTarget) { target in
            MacSmartPlaylistEditorView(
                playlist: target.playlist,
                home: home,
                session: session
            ) {
                reloadPlaylists()
            }
        }
        .confirmationDialog(
            strings.collections.deleteConfirm,
            isPresented: Binding(
                get: { deleteCollectionTarget != nil },
                set: { if !$0 { deleteCollectionTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteCollectionTarget
        ) { collection in
            Button(strings.collections.delete, role: .destructive) {
                deleteCollectionTarget = nil
                deleteCollection(collection)
            }
            Button(strings.collections.cancel, role: .cancel) {
                deleteCollectionTarget = nil
            }
        } message: { collection in
            Text(collection.name)
        }
        .confirmationDialog(
            strings.smartPlaylists.deleteConfirm,
            isPresented: Binding(
                get: { deletePlaylistTarget != nil },
                set: { if !$0 { deletePlaylistTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: deletePlaylistTarget
        ) { playlist in
            Button(strings.smartPlaylists.delete, role: .destructive) {
                deletePlaylistTarget = nil
                deletePlaylist(playlist)
            }
            Button(strings.smartPlaylists.cancel, role: .cancel) {
                deletePlaylistTarget = nil
            }
        } message: { playlist in
            Text(playlist.name)
        }
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: layout.density.rowSpacing) {
                MacLibraryMessageView(
                    title: strings.collections.emptyTitle,
                    message: strings.collections.emptyMessage
                )
                VStack(spacing: MarinerSpacing.sm) {
                    mutationErrors
                    MacCollectionActionButton(
                        title: strings.collections.new,
                        symbol: "rectangle.stack.badge.plus",
                        primary: true,
                        accessibilityLabel: strings.collections.new
                    ) {
                        isCreatingCollection = true
                    }
                    newPlaylistButton(expands: false)
                }
                .frame(maxWidth: 340)
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.bottom, layout.density.rowSpacing)
            }
            .frame(maxWidth: .infinity)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.hidden)
    }

    private var populatedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    Text(strings.collectionCount(model.orderedCards.count))
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                            headerActions(expands: true)
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: MarinerSpacing.sm) {
                                headerActions(expands: false)
                            }
                            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                                headerActions(expands: true)
                            }
                        }
                    }
                }
                storeErrors
                if viewMode == .list {
                    LazyVStack(spacing: MarinerSpacing.sm) {
                        ForEach(model.orderedCards) { item in
                            overviewListRow(item)
                        }
                    }
                } else {
                    LazyVGrid(
                        columns: MacLibraryLayout.libraryColumns(
                            typeSize: typeSize,
                            density: layout.density
                        ),
                        alignment: .leading,
                        spacing: layout.density.gridSpacing
                    ) {
                        ForEach(model.orderedCards) { item in
                            overviewGridCard(item)
                        }
                    }
                }
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func headerActions(expands: Bool) -> some View {
        MacCollectionActionButton(
            title: strings.collections.new,
            symbol: "rectangle.stack.badge.plus",
            primary: true,
            expands: expands,
            accessibilityLabel: strings.collections.new
        ) {
            isCreatingCollection = true
        }
        newPlaylistButton(expands: expands)
    }

    private func newPlaylistButton(expands: Bool) -> some View {
        MacCollectionActionButton(
            title: strings.collections.newPlaylist,
            symbol: "sparkles",
            primary: false,
            expands: expands,
            accessibilityLabel: strings.collections.newPlaylist
        ) {
            editorTarget = MacPlaylistEditorTarget(id: "new", playlist: nil)
        }
    }

    @ViewBuilder
    private var mutationErrors: some View {
        if let error = collectionsStore.mutationError {
            errorText(error)
        }
        if let error = playlistsStore.mutationError {
            errorText(error)
        }
    }

    @ViewBuilder
    private var storeErrors: some View {
        if let error = collectionsStore.mutationError {
            errorText(error)
        } else if let error = collectionsStore.errorMessage {
            MacLibraryInlineErrorView(message: error) {
                reloadCollections()
            }
        }
        if let error = playlistsStore.mutationError {
            errorText(error)
        } else if let error = playlistsStore.errorMessage {
            MacLibraryInlineErrorView(message: error) {
                reloadPlaylists()
            }
        }
    }

    private func errorText(_ message: String) -> some View {
        Text(message)
            .font(MarinerTypography.footnote)
            .foregroundStyle(MarinerPalette.error)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isStaticText)
    }

    private func overviewGridCard(_ item: CollectionOverviewItem) -> some View {
        ZStack(alignment: .topTrailing) {
            MacHomeFocusableButton(
                accessibilityLabel: MacCollectionsPresentation.overviewAccessibilityLabel(
                    item,
                    strings: strings
                ),
                cornerRadius: MarinerRadius.medium,
                action: { onSelect(item) }
            ) {
                MacCollectionOverviewCard(item: item, strings: strings)
            }
            if hasMenu(item) {
                overviewMenu(item)
                    .padding(4)
            }
        }
    }

    private func overviewListRow(_ item: CollectionOverviewItem) -> some View {
        HStack(spacing: MarinerSpacing.sm) {
            MacHomeFocusableButton(
                accessibilityLabel: MacCollectionsPresentation.overviewAccessibilityLabel(
                    item,
                    strings: strings
                ),
                cornerRadius: MarinerRadius.medium,
                action: { onSelect(item) }
            ) {
                MacCollectionOverviewRowContent(item: item, strings: strings)
            }
            if hasMenu(item) {
                overviewMenu(item)
            }
        }
    }

    private func hasMenu(_ item: CollectionOverviewItem) -> Bool {
        switch item.kind {
        case .collection:
            collectionsStore.collections.contains { $0.id == item.rawId }
        case .smartPlaylist:
            playlistsStore.playlists.contains { $0.id == item.rawId }
        }
    }

    @ViewBuilder
    private func overviewMenu(_ item: CollectionOverviewItem) -> some View {
        switch item.kind {
        case .collection:
            if let collection = collectionsStore.collections.first(where: { $0.id == item.rawId }) {
                MacCollectionMenu(accessibilityLabel: strings.moreActions(item.name)) {
                    Button {
                        renamingCollection = collection
                    } label: {
                        Label(strings.collections.rename, systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        deleteCollectionTarget = collection
                    } label: {
                        Label(strings.collections.delete, systemImage: "trash")
                    }
                }
            }
        case .smartPlaylist:
            if let playlist = playlistsStore.playlists.first(where: { $0.id == item.rawId }) {
                MacCollectionMenu(accessibilityLabel: strings.moreActions(item.name)) {
                    Button {
                        editorTarget = MacPlaylistEditorTarget(id: playlist.id, playlist: playlist)
                    } label: {
                        Label(strings.smartPlaylists.edit, systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        deletePlaylistTarget = playlist
                    } label: {
                        Label(strings.smartPlaylists.delete, systemImage: "trash")
                    }
                }
            }
        }
    }

    private func createCollection(named name: String) {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                _ = await collectionsStore.create(name: name, client: session.client)
            }
        }
    }

    private func renameCollection(_ collection: CollectionSummary, to name: String) {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await collectionsStore.rename(collection, name: name, client: session.client)
            }
        }
    }

    private func deleteCollection(_ collection: CollectionSummary) {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await collectionsStore.delete(collection, client: session.client)
            }
        }
    }

    private func deletePlaylist(_ playlist: SmartPlaylist) {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await playlistsStore.delete(playlist, client: session.client)
            }
        }
    }

    private func reload() {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task { await reloadAll() }
    }

    private func reloadCollections() {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await collectionsStore.load(client: session.client)
            }
        }
    }

    private func reloadPlaylists() {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await playlistsStore.load(client: session.client)
            }
        }
    }

    private func reloadAll() async {
        await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
            await collectionsStore.load(client: session.client)
            guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
            await playlistsStore.load(client: session.client)
        }
    }
}

private struct MacPlaylistEditorTarget: Identifiable {
    let id: String
    let playlist: SmartPlaylist?
}

/// Overview grid card visual shared by the rendered overview and smoke tests.
struct MacCollectionOverviewCard: View {
    let item: CollectionOverviewItem
    let strings: AppStrings
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            HStack {
                Image(systemName: item.kind == .smartPlaylist ? "wand.and.stars" : "rectangle.stack.fill")
                    .font(MarinerTypography.iconTitle2)
                    .foregroundStyle(MarinerPalette.accent)
                    .frame(width: 42, height: 42)
                    .background(
                        RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                            .fill(MarinerPalette.accent.opacity(0.12))
                    )
                    .accessibilityHidden(true)
                Spacer(minLength: 44)
            }
            Spacer(minLength: 0)
            Text(item.name)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if item.kind == .smartPlaylist {
                Text(strings.collections.smart)
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.accent)
                    .padding(.horizontal, MarinerSpacing.sm)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(MarinerPalette.accent.opacity(0.14)))
                    .overlay(
                        Capsule().stroke(MarinerPalette.accent.opacity(0.35), lineWidth: 1)
                    )
            } else if let count = item.itemCount {
                Text(strings.itemCount(count))
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
        .contentShape(Rectangle())
    }
}

/// Overview list row visual.
struct MacCollectionOverviewRowContent: View {
    let item: CollectionOverviewItem
    let strings: AppStrings
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        HStack(spacing: MarinerSpacing.md) {
            Image(systemName: item.kind == .smartPlaylist ? "wand.and.stars" : "rectangle.stack.fill")
                .foregroundStyle(MarinerPalette.accent)
                .frame(width: 40, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                        .fill(MarinerPalette.accent.opacity(0.12))
                )
                .accessibilityHidden(true)
            Text(item.name)
                .font(MarinerTypography.bodySemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: MarinerSpacing.sm)
            if item.kind == .smartPlaylist {
                Text(strings.collections.smart)
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.accent)
                    .padding(.horizontal, MarinerSpacing.sm)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(MarinerPalette.accent.opacity(0.14)))
            } else if let count = item.itemCount {
                Text(strings.itemCount(count))
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
        .contentShape(Rectangle())
    }
}
