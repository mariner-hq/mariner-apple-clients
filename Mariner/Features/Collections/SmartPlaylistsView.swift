import MarinerKit
import SwiftUI

struct SmartPlaylistsView: View {
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var playlists: [SmartPlaylist] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var editorTarget: EditorTarget?
    @State private var deleteTarget: SmartPlaylist?
    @State private var isDeleting = false

    private struct EditorTarget: Identifiable {
        let id: String
        let playlist: SmartPlaylist?
    }

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 20)
                .padding(.top, 8)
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
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .smartPlaylistsDidChange)) { _ in
            Task { await load() }
        }
        .sheet(item: $editorTarget) { target in
            SmartPlaylistEditorView(playlist: target.playlist, client: client) {
                Task { await load() }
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
                    Task { await delete(target) }
                }
            }
            Button(strings.smartPlaylists.cancel, role: .cancel) { deleteTarget = nil }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            LoadingStateView(label: strings.common.loading)
        } else if let errorMessage {
            MarinerMessageView(
                title: strings.smartPlaylists.couldNotLoad,
                message: errorMessage,
                actionTitle: strings.common.tryAgain,
                action: { Task { await load() } }
            )
        } else if playlists.isEmpty {
            MarinerMessageView(
                title: strings.smartPlaylists.emptyTitle,
                message: strings.smartPlaylists.emptyMessage
            )
        } else {
            VStack(spacing: 10) {
                ForEach(playlists) { playlist in
                    HStack(spacing: 8) {
                        NavigationLink(value: AppRoute.smartPlaylist(id: playlist.id, name: playlist.name)) {
                            HStack(spacing: 12) {
                                Image(systemName: "wand.and.stars")
                                    .foregroundStyle(MarinerPalette.accent)
                                    .frame(width: 42, height: 42)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(MarinerPalette.accent.opacity(0.12))
                                    )
                                    .accessibilityHidden(true)
                                Text(playlist.name)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(MarinerPalette.textFoam)
                                    .lineLimit(2)
                                Spacer(minLength: 0)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(MarinerPalette.surfaceContainer)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                            )
                            .accessibilityElement(children: .combine)
                        }
                        .buttonStyle(.plain)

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
                                .frame(width: 36, height: 44)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                        .accessibilityLabel(playlist.name)
                    }
                }
            }
        }
    }

    private func delete(_ playlist: SmartPlaylist) async {
        guard !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        do {
            try await client.deleteSmartPlaylist(id: playlist.id)
            playlists.removeAll { $0.id == playlist.id }
        } catch MarinerError.unauthorized {
            session.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            playlists = try await client.smartPlaylists()
        } catch MarinerError.unauthorized {
            session.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct SmartPlaylistDetailView: View {
    let playlistId: String
    let name: String
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var items: [LibraryEntry] = []
    @State private var total = 0
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var playlist: SmartPlaylist?
    @State private var showEditor = false
    @State private var showDeleteConfirm = false

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 20)
                .padding(.top, 8)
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
        .task { await load() }
        .sheet(isPresented: $showEditor) {
            SmartPlaylistEditorView(playlist: playlist, client: client) {
                NotificationCenter.default.post(name: .smartPlaylistsDidChange, object: nil)
                Task { await load() }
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
        if isLoading && items.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let errorMessage, items.isEmpty {
            MarinerMessageView(
                title: strings.smartPlaylists.couldNotLoad,
                message: errorMessage,
                actionTitle: strings.common.tryAgain,
                action: { Task { await load() } }
            )
        } else if items.isEmpty {
            MarinerMessageView(title: strings.smartPlaylists.emptyTitle, message: strings.smartPlaylists.emptyMessage)
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 132), spacing: 12, alignment: .top)],
                alignment: .leading,
                spacing: 18
            ) {
                ForEach(items) { entry in
                    NavigationLink(value: AppRoute(entry: entry)) {
                        PosterCardView(data: entry.posterCardData, client: client)
                    }
                    .buttonStyle(.plain)
                }
            }
            if items.count < total {
                LoadMoreButton(isLoading: isLoadingMore) {
                    Task { await loadMore() }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
            }
        }
    }

    private func deletePlaylist() async {
        do {
            try await client.deleteSmartPlaylist(id: playlistId)
            NotificationCenter.default.post(name: .smartPlaylistsDidChange, object: nil)
            dismiss()
        } catch MarinerError.unauthorized {
            session.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let page = try await client.smartPlaylistItems(id: playlistId, offset: 0, limit: 40)
            items = page.items
            total = page.total
            if let all = try? await client.smartPlaylists() {
                playlist = all.first { $0.id == playlistId }
            }
        } catch MarinerError.unauthorized {
            session.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard !isLoadingMore, items.count < total else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await client.smartPlaylistItems(id: playlistId, offset: items.count, limit: 40)
            var seen = Set(items.map(\.id))
            for entry in page.items where !seen.contains(entry.id) {
                items.append(entry)
                seen.insert(entry.id)
            }
            total = page.total
        } catch MarinerError.unauthorized {
            session.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
