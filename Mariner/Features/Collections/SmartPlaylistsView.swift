import MarinerKit
import SwiftUI

struct SmartPlaylistsView: View {
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var playlists: [SmartPlaylist] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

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
        .task { await load() }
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
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MarinerPalette.textMuted)
                                .accessibilityHidden(true)
                        }
                        .padding(14)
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
                }
            }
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
    @Environment(SessionStore.self) private var session
    @State private var items: [LibraryEntry] = []
    @State private var total = 0
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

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
        .task { await load() }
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

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let page = try await client.smartPlaylistItems(id: playlistId, offset: 0, limit: 40)
            items = page.items
            total = page.total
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
