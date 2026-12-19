import MarinerKit
import SwiftUI

enum CollectionsOverviewMode {
    case all
    case smartPlaylists
}

struct CollectionsView: View {
    let client: MarinerClient

    var body: some View {
        CollectionsOverviewScreen(mode: .all, client: client)
    }
}

struct CollectionsOverviewScreen: View {
    @MarinerStrings private var strings
    let mode: CollectionsOverviewMode
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(\.marinerLayout) private var layout
    @State private var collectionsStore = CollectionsStore()
    @State private var playlistsStore = SmartPlaylistsStore()
    @State private var sort = CollectionOverviewSort.defaultSort
    @State private var isListView = false
    @State private var showCreate = false
    @State private var newName = ""
    @State private var renaming: CollectionSummary?
    @State private var renameName = ""
    @State private var editorTarget: EditorTarget?
    @State private var deletePlaylistTarget: SmartPlaylist?

    private struct EditorTarget: Identifiable {
        let id: String
        let playlist: SmartPlaylist?
    }

    private var cards: [CollectionOverviewItem] {
        switch mode {
        case .all:
            return CollectionOverview.items(
                collections: collectionsStore.collections,
                playlists: playlistsStore.playlists
            )
        case .smartPlaylists:
            return CollectionOverview.items(collections: [], playlists: playlistsStore.playlists)
        }
    }

    private var activeSort: CollectionOverviewSort {
        if mode == .smartPlaylists && sort.field == .count {
            return CollectionOverviewSort(field: .name, direction: sort.direction)
        }
        return sort
    }

    private var orderedCards: [CollectionOverviewItem] {
        CollectionOverview.sorted(cards, by: activeSort)
    }

    private var storesLoaded: Bool {
        switch mode {
        case .all: collectionsStore.hasLoaded && playlistsStore.hasLoaded
        case .smartPlaylists: playlistsStore.hasLoaded
        }
    }

    private var storesLoading: Bool {
        switch mode {
        case .all: collectionsStore.isLoading || playlistsStore.isLoading
        case .smartPlaylists: playlistsStore.isLoading
        }
    }

    private var combinedError: String? {
        // Mutation failures stay inline beside the empty state or populated
        // rows; only a failed initial/load fetch replaces the screen.
        if collectionsStore.mutationError != nil || playlistsStore.mutationError != nil {
            return nil
        }
        switch mode {
        case .all:
            if collectionsStore.collections.isEmpty, let error = collectionsStore.errorMessage {
                return error
            }
            if playlistsStore.playlists.isEmpty, let error = playlistsStore.errorMessage {
                return error
            }
            return collectionsStore.errorMessage ?? playlistsStore.errorMessage
        case .smartPlaylists:
            return playlistsStore.errorMessage
        }
    }

    private var isInitialLoading: Bool {
        guard cards.isEmpty else { return false }
        if combinedError != nil { return false }
        return !storesLoaded || storesLoading
    }

    private var isStandalone: Bool { cards.isEmpty }

    private var title: String {
        mode == .all ? strings.collections.title : strings.smartPlaylists.title
    }

    private var couldNotLoadTitle: String {
        mode == .all ? strings.collections.couldNotLoad : strings.smartPlaylists.couldNotLoad
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: isStandalone) {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
                .marinerContentWidth()
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: title)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !cards.isEmpty {
                    sortMenu
                    viewToggle
                }
            }
        }
        .task { await reloadAll() }
        .onReceive(NotificationCenter.default.publisher(for: .collectionsDidChange)) { _ in
            guard mode == .all else { return }
            Task { await collectionsStore.load(client: client) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .smartPlaylistsDidChange)) { _ in
            Task { await playlistsStore.load(client: client) }
        }
        .onChange(of: collectionsStore.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .onChange(of: playlistsStore.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .alert(strings.collections.new, isPresented: $showCreate) {
            TextField(strings.collections.namePlaceholder, text: $newName)
            Button(strings.collections.create) {
                let name = newName
                Task { await collectionsStore.create(name: name, client: client) }
            }
            Button(strings.collections.cancel, role: .cancel) {}
        }
        .alert(
            strings.collections.rename,
            isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )
        ) {
            TextField(strings.collections.namePlaceholder, text: $renameName)
            Button(strings.collections.save) {
                guard let target = renaming else { return }
                let name = renameName
                renaming = nil
                Task { await collectionsStore.rename(target, name: name, client: client) }
            }
            Button(strings.collections.cancel, role: .cancel) { renaming = nil }
        }
        .sheet(item: $editorTarget) { target in
            SmartPlaylistEditorView(playlist: target.playlist, client: client) {
                Task { await playlistsStore.load(client: client) }
            }
        }
        .confirmationDialog(
            strings.smartPlaylists.deleteConfirm,
            isPresented: Binding(
                get: { deletePlaylistTarget != nil },
                set: { if !$0 { deletePlaylistTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = deletePlaylistTarget {
                Button(strings.smartPlaylists.delete, role: .destructive) {
                    deletePlaylistTarget = nil
                    Task { await playlistsStore.delete(target, client: client) }
                }
            }
            Button(strings.smartPlaylists.cancel, role: .cancel) { deletePlaylistTarget = nil }
        }
    }

    @ViewBuilder
    private var content: some View {
        if cards.isEmpty {
            if isInitialLoading {
                LoadingStateView(label: strings.common.loading)
            } else if let error = combinedError {
                MarinerMessageView(
                    title: couldNotLoadTitle,
                    message: error,
                    actionTitle: strings.common.tryAgain,
                    action: { Task { await reloadAll() } }
                )
            } else {
                emptyState
            }
        } else {
            populatedContent
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            MarinerMessageView(
                title: mode == .all ? strings.collections.emptyTitle : strings.smartPlaylists.emptyTitle,
                message: mode == .all ? strings.collections.emptyMessage : strings.smartPlaylists.emptyMessage
            )
            VStack(spacing: 10) {
                if mode == .all, let error = collectionsStore.mutationError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isStaticText)
                }
                if let error = playlistsStore.mutationError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isStaticText)
                }
                if mode == .all {
                    createCollectionButton
                        .buttonStyle(PrimaryButtonStyle())
                }
                if mode == .all {
                    newPlaylistButton
                        .buttonStyle(SecondaryButtonStyle())
                } else {
                    newPlaylistButton
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
            .frame(maxWidth: 340)
            .padding(.horizontal, 32)
        }
    }

    @ViewBuilder
    private var populatedContent: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            header
            if mode == .all {
                storeErrors(
                    isMutation: collectionsStore.mutationError != nil,
                    message: collectionsStore.mutationError ?? collectionsStore.errorMessage,
                    retry: { Task { await collectionsStore.load(client: client) } }
                )
            }
            storeErrors(
                isMutation: playlistsStore.mutationError != nil,
                message: playlistsStore.mutationError ?? playlistsStore.errorMessage,
                retry: { Task { await playlistsStore.load(client: client) } }
            )
            if isListView {
                LazyVStack(spacing: 8) {
                    ForEach(orderedCards) { item in
                        listRow(item)
                    }
                }
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)],
                    alignment: .leading,
                    spacing: 12
                ) {
                    ForEach(orderedCards) { item in
                        gridCard(item)
                    }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            if mode == .all {
                Text(strings.collectionCount(orderedCards.count))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    headerActions
                }
                VStack(spacing: 10) {
                    headerActions
                }
            }
        }
    }

    @ViewBuilder
    private var headerActions: some View {
        if mode == .all {
            createCollectionButton
                .buttonStyle(PrimaryButtonStyle())
        }
        newPlaylistButton
            .buttonStyle(SecondaryButtonStyle())
    }

    private var createCollectionButton: some View {
        Button {
            newName = ""
            showCreate = true
        } label: {
            Label(strings.collections.new, systemImage: "rectangle.stack.badge.plus")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var newPlaylistButton: some View {
        Button {
            editorTarget = EditorTarget(id: "new", playlist: nil)
        } label: {
            Label(strings.collections.newPlaylist, systemImage: "sparkles")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(availableSortFields) { field in
                Button {
                    sort.field = field
                } label: {
                    if activeSort.field == field {
                        Label(sortFieldLabel(field), systemImage: "checkmark")
                    } else {
                        Text(sortFieldLabel(field))
                    }
                }
            }
            Divider()
            ForEach(CollectionOverviewSortDirection.allCases) { direction in
                Button {
                    sort.direction = direction
                } label: {
                    let label = direction == .asc ? strings.collections.sortAscending : strings.collections.sortDescending
                    if activeSort.direction == direction {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(strings.browse.sort)
    }

    private var viewToggle: some View {
        Button {
            isListView.toggle()
        } label: {
            Image(systemName: isListView ? "square.grid.2x2" : "list.bullet")
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(isListView ? strings.browse.gridView : strings.browse.listView)
    }

    private var availableSortFields: [CollectionOverviewSortField] {
        mode == .all ? [.name, .count] : [.name]
    }

    private func sortFieldLabel(_ field: CollectionOverviewSortField) -> String {
        switch field {
        case .name: strings.collections.sortName
        case .count: strings.collections.sortItemCount
        }
    }

    private func destination(for item: CollectionOverviewItem) -> AppRoute {
        switch item.kind {
        case .collection:
            return .collection(id: item.rawId, name: item.name)
        case .smartPlaylist:
            return .smartPlaylist(id: item.rawId, name: item.name)
        }
    }

    private func gridCard(_ item: CollectionOverviewItem) -> some View {
        ZStack(alignment: .topTrailing) {
            NavigationLink(value: destination(for: item)) {
                CollectionOverviewCardBody(item: item, strings: strings)
            }
            .buttonStyle(.plain)
            overviewMenu(item)
                .padding(4)
        }
    }

    private func listRow(_ item: CollectionOverviewItem) -> some View {
        HStack(spacing: 8) {
            NavigationLink(value: destination(for: item)) {
                HStack(spacing: 12) {
                    overviewIcon(item)
                    Text(item.name)
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    trailingLabel(item)
                }
                .padding(MarinerSpacing.compact)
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
            }
            .buttonStyle(.plain)
            overviewMenu(item)
        }
    }

    private func overviewIcon(_ item: CollectionOverviewItem) -> some View {
        Image(systemName: item.kind == .smartPlaylist ? "wand.and.stars" : "rectangle.stack.fill")
            .foregroundStyle(MarinerPalette.accent)
            .frame(width: 40, height: 40)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .fill(MarinerPalette.accent.opacity(0.12))
            )
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func trailingLabel(_ item: CollectionOverviewItem) -> some View {
        if item.kind == .smartPlaylist {
            Text(strings.collections.smart)
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(MarinerPalette.accent.opacity(0.14)))
        } else if let count = item.itemCount {
            Text(strings.itemCount(count))
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
        }
    }

    private func overviewMenu(_ item: CollectionOverviewItem) -> some View {
        Menu {
            switch item.kind {
            case .collection:
                if let collection = collectionsStore.collections.first(where: { $0.id == item.rawId }) {
                    Button {
                        renameName = collection.name
                        renaming = collection
                    } label: {
                        Label(strings.collections.rename, systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        Task { await collectionsStore.delete(collection, client: client) }
                    } label: {
                        Label(strings.collections.delete, systemImage: "trash")
                    }
                }
            case .smartPlaylist:
                if let playlist = playlistsStore.playlists.first(where: { $0.id == item.rawId }) {
                    Button {
                        editorTarget = EditorTarget(id: playlist.id, playlist: playlist)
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
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: 44, height: 44)
                .foregroundStyle(MarinerPalette.textMuted)
        }
        .accessibilityLabel(item.name)
    }

    @ViewBuilder
    private func storeErrors(
        isMutation: Bool,
        message: String?,
        retry: @escaping () -> Void
    ) -> some View {
        if let message {
            if isMutation {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                MarinerInlineErrorView(message: message, retry: retry)
            }
        }
    }

    private func reloadAll() async {
        if mode == .all {
            await collectionsStore.load(client: client)
        }
        await playlistsStore.load(client: client)
    }
}

private struct CollectionOverviewCardBody: View {
    let item: CollectionOverviewItem
    let strings: AppStrings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MarinerPalette.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(MarinerPalette.accent.opacity(0.14)))
                    .overlay(
                        Capsule().stroke(MarinerPalette.accent.opacity(0.35), lineWidth: 1)
                    )
            } else if let count = item.itemCount {
                Text(strings.itemCount(count))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
        }
        .padding(MarinerSpacing.md)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .topLeading)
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
