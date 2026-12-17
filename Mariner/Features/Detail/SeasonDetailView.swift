import MarinerKit
import SwiftUI

/// Season detail: header, genres, paginated episodes and aggregated credits.
struct SeasonDetailView: View {
    let seasonId: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = SeasonDetailStore()

    var body: some View {
        ScrollView {
            content
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome()
        .task(id: seasonId) {
            await store.load(seasonId: seasonId, client: client)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            LoadingStateView(label: "Loading season...")
        case let .failed(message):
            MarinerMessageView(
                title: "Could not load this season",
                message: message,
                actionTitle: "Try again",
                action: {
                    Task { await store.load(seasonId: seasonId, client: client, force: true) }
                }
            )
            .padding(.top, 32)
        case let .loaded(detail):
            SeasonDetailContent(
                detail: detail,
                episodes: store.episodes,
                hasMore: store.hasMore,
                isLoadingMore: store.isLoadingMore,
                loadMoreError: store.loadMoreError,
                client: client,
                onLoadMore: {
                    Task { await store.loadMore(client: client) }
                }
            )
        }
    }
}

private struct SeasonDetailContent: View {
    let detail: SeasonDetail
    let episodes: [MediaItem]
    let hasMore: Bool
    let isLoadingMore: Bool
    let loadMoreError: String?
    let client: MarinerClient
    let onLoadMore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            DetailHeroView(
                title: detail.season.displayTitle,
                eyebrow: detail.show.displayTitle,
                metadata: detail.season.detailMetadata,
                overview: detail.season.overview,
                backdropPath: detail.season.backdropUrl,
                posterPath: detail.season.posterUrl,
                client: client
            )

            GenreChipRow(genres: detail.genres)

            DetailSectionView(title: "Episodes") {
                if episodes.isEmpty {
                    DetailCardView {
                        Text("No episodes are available for this season yet.")
                            .font(.subheadline)
                            .foregroundStyle(MarinerPalette.textMuted)
                    }
                } else {
                    VStack(spacing: 10) {
                        ForEach(episodes) { episode in
                            NavigationLink(value: AppRoute.player(episode.id)) {
                                DetailCardView {
                                    EpisodeRowView(item: episode, client: client)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Play \(episode.displayTitle)")
                        }

                        if let loadMoreError {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(loadMoreError)
                                    .font(.footnote)
                                    .foregroundStyle(MarinerPalette.error)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button("Try again", action: onLoadMore)
                                    .buttonStyle(SecondaryButtonStyle())
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(MarinerPalette.error.opacity(0.1))
                            )
                        }

                        if hasMore {
                            LoadMoreButton(isLoading: isLoadingMore, action: onLoadMore)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 4)
                        }
                    }
                }
            }

            CastCrewSectionView(cast: detail.cast, crew: detail.crew, client: client)
        }
    }
}
