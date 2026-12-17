import MarinerKit
import SwiftUI

struct SmartPlaylistsView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = SmartPlaylistsStore()
    @State private var didLoad = false
    @State private var editorTarget: EditorTarget?
    @State private var deleteTarget: SmartPlaylist?

    private struct EditorTarget: Identifiable {
        let id: String
        let playlist: SmartPlaylist?
    }

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.smartPlaylists.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editorTarget = EditorTarget(id: "new", playlist: nil)
                } label: {
                    Image(systemName: "plus")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(strings.smartPlaylists.new)
            }
        }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: .smartPlaylistsDidChange)) { _ in
            Task { await reload() }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .sheet(item: $editorTarget) { target in
            SmartPlaylistEditorView(playlist: target.playlist, client: client) {
                Task { await reload() }
            }
        }
        .confirmationDialog(
            strings.smartPlaylists.deleteConfirm,
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = deleteTarget {
                Button(strings.smartPlaylists.delete, role: .destructive) {
                    deleteTarget = nil
                    Task { await store.delete(target, client: client) }
                }
            }
            Button(strings.smartPlaylists.cancel, role: .cancel) { deleteTarget = nil }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.playlists.isEmpty && !didLoad {
            LoadingStateView(label: strings.common.loading)
        } else if let errorMessage = store.errorMessage, store.playlists.isEmpty {
            MarinerMessageView(
                title: strings.smartPlaylists.couldNotLoad,
                message: errorMessage,
                actionTitle: strings.common.tryAgain,
                action: { Task { await reload() } }
            )
        } else if store.playlists.isEmpty {
            MarinerMessageView(
                title: strings.smartPlaylists.emptyTitle,
                message: strings.smartPlaylists.emptyMessage
            )
        } else {
            VStack(spacing: 10) {
                if let errorMessage = store.mutationError {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                }
                ForEach(store.playlists) { playlist in
                    HStack(spacing: 8) {
                        NavigationLink(value: AppRoute.smartPlaylist(id: playlist.id, name: playlist.name)) {
                            playlistRow(playlist)
                        }
                        .buttonStyle(.plain)
                        playlistMenu(playlist)
                    }
                }
            }
        }
    }

    private func playlistRow(_ playlist: SmartPlaylist) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "wand.and.stars")
                .foregroundStyle(MarinerPalette.accent)
                .frame(width: 42, height: 42)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                        .fill(MarinerPalette.accent.opacity(0.12))
                )
                .accessibilityHidden(true)
            Text(playlist.name)
                .font(MarinerTypography.bodySemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .lineLimit(2)
            Spacer(minLength: 0)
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

    private func playlistMenu(_ playlist: SmartPlaylist) -> some View {
        Menu {
            Button {
                editorTarget = EditorTarget(id: playlist.id, playlist: playlist)
            } label: {
                Label(strings.smartPlaylists.edit, systemImage: "pencil")
            }
            Button(role: .destructive) {
                deleteTarget = playlist
            } label: {
                Label(strings.smartPlaylists.delete, systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: 44, height: 44)
                .foregroundStyle(MarinerPalette.textMuted)
        }
        .accessibilityLabel(playlist.name)
    }

    private func reload() async {
        await store.load(client: client)
        didLoad = true
    }
}

struct SmartPlaylistDetailView: View {
    @MarinerStrings private var strings
    let playlistId: String
    let name: String
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var store: SmartPlaylistDetailStore
    @State private var didLoad = false
    @State private var showEditor = false
    @State private var showDeleteConfirm = false

    init(playlistId: String, name: String, client: MarinerClient) {
        self.playlistId = playlistId
        self.name = name
        self.client = client
        _store = State(initialValue: SmartPlaylistDetailStore(playlistId: playlistId))
    }

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showEditor = true
                    } label: {
                        Label(strings.smartPlaylists.edit, systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label(strings.smartPlaylists.delete, systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(name)
            }
        }
        .task { await reload() }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .sheet(isPresented: $showEditor) {
            SmartPlaylistEditorView(playlist: store.playlist, client: client) {
                NotificationCenter.default.post(name: .smartPlaylistsDidChange, object: nil)
                Task { await reload() }
            }
        }
        .confirmationDialog(
            strings.smartPlaylists.deleteConfirm,
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(strings.smartPlaylists.delete, role: .destructive) {
                Task { await deletePlaylist() }
            }
            Button(strings.smartPlaylists.cancel, role: .cancel) {}
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.items.isEmpty && !didLoad {
            LoadingStateView(label: strings.common.loading)
        } else if let errorMessage = store.errorMessage, store.items.isEmpty {
            MarinerMessageView(
                title: strings.smartPlaylists.couldNotLoad,
                message: errorMessage,
                actionTitle: strings.common.tryAgain,
                action: { Task { await reload() } }
            )
        } else if store.items.isEmpty {
            MarinerMessageView(
                title: strings.smartPlaylists.emptyTitle,
                message: strings.smartPlaylists.emptyMessage
            )
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 132), spacing: 12, alignment: .top)],
                alignment: .leading,
                spacing: 18
            ) {
                ForEach(store.items) { entry in
                    NavigationLink(value: AppRoute(entry: entry)) {
                        PosterCardView(data: entry.posterCardData(in: strings), client: client)
                    }
                    .buttonStyle(.plain)
                }
            }
            if store.hasMore {
                LoadMoreButton(isLoading: store.isLoadingMore) {
                    Task { await store.loadMore(client: client) }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, MarinerSpacing.md)
            }
        }
    }

    private func reload() async {
        await store.load(client: client)
        didLoad = true
    }

    private func deletePlaylist() async {
        if await store.delete(client: client) {
            NotificationCenter.default.post(name: .smartPlaylistsDidChange, object: nil)
            dismiss()
        }
    }
}
