import MarinerKit
import SwiftUI

/// Smart playlist detail inside the Collections destination. Shows the
/// auto-updating badge, localized rule summary, count and view toggle, keeps
/// loaded rows and metadata through refresh and page failures, and offers edit
/// and confirmed delete actions.
struct MacSmartPlaylistDetailView: View {
    @MarinerStrings private var strings
    let playlistId: String
    let playlistName: String
    let home: HomeStore
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    let onBack: () -> Void
    let onDeleted: () -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var store: SmartPlaylistDetailStore
    @State private var lookup = SmartPlaylistLookupStore()
    @State private var showEditor = false
    @State private var showDeleteConfirm = false
    @State private var viewMode: MacCollectionViewMode = .grid

    init(
        playlistId: String,
        playlistName: String,
        home: HomeStore,
        session: SessionStore.Session,
        refreshRevision: UInt64,
        onOpen: @escaping (MacMediaTarget) -> Void,
        onBack: @escaping () -> Void,
        onDeleted: @escaping () -> Void
    ) {
        self.playlistId = playlistId
        self.playlistName = playlistName
        self.home = home
        self.session = session
        self.refreshRevision = refreshRevision
        self.onOpen = onOpen
        self.onBack = onBack
        self.onDeleted = onDeleted
        _store = State(initialValue: SmartPlaylistDetailStore(playlistId: playlistId))
    }

    private var personIDs: [String] {
        SmartPlaylistRuleSummary.personIDs(in: store.playlist?.rules)
    }

    private var personIDsKey: String {
        personIDs.joined(separator: ",")
    }

    private var libraries: [MediaLibrary] {
        guard case let .loaded(feed) = home.state else { return [] }
        return feed.libraries
    }

    private var lookups: SmartPlaylistLookupNames {
        MacCollectionsPresentation.smartPlaylistLookups(
            genres: lookup.genres,
            libraries: libraries,
            personNames: lookup.personNames,
            strings: strings
        )
    }

    private var hasHeader: Bool {
        store.playlist != nil
    }

    private var isStandalone: Bool {
        if hasHeader { return false }
        if !store.items.isEmpty { return false }
        return true
    }

    private var displayName: String {
        store.playlist?.name ?? playlistName
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                if let playlist = store.playlist {
                    header(playlist)
                }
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
        .navigationTitle(displayName)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                MacCollectionViewToggleButton(mode: $viewMode)
            }
        }
        .task {
            await reload()
        }
        .task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await lookup.loadGenres(client: session.client)
                guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
                await home.load(client: session.client)
            }
        }
        .task(id: personIDsKey) {
            let ids = personIDs
            guard !ids.isEmpty else { return }
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await lookup.loadPersonNames(ids: ids, client: session.client)
            }
        }
        .onChange(of: refreshRevision) { _, _ in
            reloadFromAction()
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
            }
        }
        .onChange(of: lookup.authExpired) { _, expired in
            if expired {
                MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
            }
        }
        .sheet(isPresented: $showEditor) {
            MacSmartPlaylistEditorView(
                playlist: store.playlist,
                home: home,
                session: session
            ) {
                reloadFromAction()
            }
        }
        .confirmationDialog(
            strings.smartPlaylists.deleteConfirm,
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(strings.smartPlaylists.delete, role: .destructive) {
                deletePlaylist()
            }
            Button(strings.smartPlaylists.cancel, role: .cancel) {}
        } message: {
            Text(displayName)
        }
    }

    private func header(_ playlist: SmartPlaylist) -> some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            MacCollectionBackButton(title: strings.collections.title) {
                onBack()
            }
            HStack(alignment: .top, spacing: MarinerSpacing.md) {
                VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                    Text(playlist.name)
                        .font(MarinerTypography.screenTitle)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    autoUpdatingBadge
                    Text(playlist.ruleSummary(strings: strings, lookups: lookups))
                        .font(MarinerTypography.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(strings.itemCount(store.total))
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize {
                    headerActions
                }
            }
            if typeSize.isAccessibilitySize {
                headerActions
            }
        }
    }

    private var headerActions: some View {
        MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
            MacCollectionActionButton(
                title: strings.smartPlaylists.edit,
                symbol: "pencil",
                primary: false,
                isEnabled: store.playlist != nil && !store.isLoading,
                accessibilityLabel: strings.smartPlaylists.edit
            ) {
                showEditor = true
            }
            MacCollectionIconButton(
                symbol: "trash",
                label: strings.smartPlaylists.delete,
                isDestructive: true,
                isEnabled: store.playlist != nil && !store.isLoading
            ) {
                showDeleteConfirm = true
            }
        }
    }

    private var autoUpdatingBadge: some View {
        HStack(spacing: 5) {
            Image(systemName: "sparkles")
                .font(MarinerTypography.captionSemibold)
                .accessibilityHidden(true)
            Text(strings.collections.autoUpdating)
                .font(MarinerTypography.captionSemibold)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(MarinerPalette.accent)
        .padding(.horizontal, MarinerSpacing.ten)
        .padding(.vertical, 4)
        .background(Capsule().fill(MarinerPalette.accent.opacity(0.14)))
        .overlay(
            Capsule().stroke(
                MarinerPalette.accent.opacity(layout.focus.ringOpacity),
                lineWidth: layout.focus.borderWidth
            )
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strings.collections.autoUpdatingTooltip)
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && !store.hasLoaded && store.items.isEmpty && store.playlist == nil {
            MacLibraryLoadingView(label: strings.common.loading)
        } else if let error = store.loadError, store.items.isEmpty, store.playlist == nil {
            MacLibraryMessageView(
                title: strings.smartPlaylists.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: reloadFromAction
            )
        } else if store.items.isEmpty {
            if let error = store.loadError {
                MacLibraryInlineErrorView(message: error, retry: reloadFromAction)
            } else if !isStandalone || hasHeader {
                MacLibraryMessageView(
                    title: strings.collections.noMatchesTitle,
                    message: ""
                )
            } else {
                MacLibraryLoadingView(label: strings.common.loading)
            }
        } else {
            if let error = store.loadError {
                MacLibraryInlineErrorView(message: error, retry: reloadFromAction)
            }
            if viewMode == .list {
                LazyVStack(spacing: MarinerSpacing.sm) {
                    ForEach(store.items) { entry in
                        MacCollectionEntryRow(
                            data: entry.macPosterData(in: strings, locale: locale),
                            client: session.client,
                            onOpen: { onOpen(MacMediaTarget(entry: entry)) }
                        )
                    }
                }
            } else {
                MacLibraryAdaptivePosterGrid(items: store.items) { entry in
                    MacLibraryPosterButton(
                        data: entry.macPosterData(in: strings, locale: locale),
                        client: session.client,
                        onOpen: { onOpen(MacMediaTarget(entry: entry)) }
                    )
                }
            }
            if let loadMoreError = store.loadMoreError {
                MacLibraryInlineErrorView(message: loadMoreError, retry: loadMore)
            } else if store.hasMore {
                MacLibraryLoadMoreButton(isLoading: store.isLoadingMore, action: loadMore)
                    .frame(maxWidth: .infinity)
                    .padding(.top, MarinerSpacing.xs)
            }
        }
    }

    private func reload() async {
        await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
            await store.load(client: session.client)
        }
    }

    private func reloadFromAction() {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task { await reload() }
    }

    private func loadMore() {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                await store.loadMore(client: session.client)
            }
        }
    }

    private func deletePlaylist() {
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                let deleted = await store.delete(client: session.client)
                if deleted, MacCollectionSessionGate.isCurrent(session, in: sessionStore) {
                    onDeleted()
                }
            }
        }
    }
}
