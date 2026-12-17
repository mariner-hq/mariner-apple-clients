import MarinerKit
import SwiftUI

/// Movie, episode or music-track detail screen.
struct ItemDetailView: View {
    let itemId: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = ItemDetailStore()

    var body: some View {
        ScrollView {
            content
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome()
        .task(id: itemId) {
            await store.load(itemId: itemId, client: client)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized()
            }
        }
        .alert(
            "Could not update favorites",
            isPresented: Binding(
                get: { store.favoriteError != nil },
                set: { if !$0 { store.clearFavoriteError() } }
            )
        ) {
            Button("OK", role: .cancel) { store.clearFavoriteError() }
        } message: {
            Text(store.favoriteError ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            LoadingStateView(label: "Loading details...")
        case let .failed(message):
            MarinerMessageView(
                title: "Could not load this title",
                message: message,
                actionTitle: "Try again",
                action: {
                    Task { await store.load(itemId: itemId, client: client, force: true) }
                }
            )
            .padding(.top, 32)
        case let .loaded(item):
            ItemDetailContent(
                item: item,
                isFavorite: store.isFavorite,
                isUpdatingFavorite: store.isUpdatingFavorite,
                client: client,
                onToggleFavorite: {
                    Task { await store.toggleFavorite(client: client) }
                }
            )
        }
    }
}

private struct ItemDetailContent: View {
    let item: MediaItem
    let isFavorite: Bool
    let isUpdatingFavorite: Bool
    let client: MarinerClient
    let onToggleFavorite: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            DetailHeroView(
                title: item.displayTitle,
                eyebrow: item.showTitle,
                metadata: item.detailMetadata,
                overview: item.overview,
                backdropPath: item.backdropUrl,
                posterPath: item.posterUrl,
                client: client
            ) {
                HStack(spacing: 10) {
                    NavigationLink(value: AppRoute.player(item.id)) {
                        AccentActionLabel(title: "Play", systemImage: "play.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play \(item.displayTitle)")
                    FavoriteButton(
                        isFavorite: isFavorite,
                        isUpdating: isUpdatingFavorite,
                        action: onToggleFavorite
                    )
                }
            }

            GenreChipRow(genres: item.genres ?? [])

            if !detailRows.isEmpty {
                DetailSectionView(title: "Details") {
                    DetailCardView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(detailRows.enumerated()), id: \.offset) { index, row in
                                if index > 0 {
                                    Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                                }
                                DetailInfoRow(label: row.label, value: row.value)
                            }
                        }
                    }
                }
            }

            CastCrewSectionView(cast: item.cast ?? [], crew: item.crew ?? [], client: client)
        }
    }

    private var detailRows: [(label: String, value: String)] {
        var rows: [(String, String)] = []
        if let tagline = item.tagline?.trimmedNonEmpty {
            rows.append(("Tagline", tagline))
        }
        if let releaseDate = item.releaseDate?.trimmedNonEmpty {
            rows.append(("Released", releaseDate))
        }
        if let status = item.status?.trimmedNonEmpty {
            rows.append(("Status", status))
        }
        if let code = MediaFormatting.episodeCode(
            season: item.seasonNumber,
            episode: item.episodeNumber
        ) {
            rows.append(("Episode", code))
        }
        if let companies = item.companies?.map(\.name), !companies.isEmpty {
            rows.append(("Studio", companies.joined(separator: ", ")))
        }
        return rows
    }
}
