import MarinerKit
import SwiftUI

/// Season detail: header, genres, paginated episodes and aggregated credits.
struct SeasonDetailView: View {
    @MarinerStrings private var strings
    let seasonId: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = SeasonDetailStore()
    @State private var relatedStore = RelatedTitlesStore()

    private var isStandaloneState: Bool {
        store.state.value == nil
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: isStandaloneState) {
            content
                .marinerContentWidth()
                .padding(.bottom, 32)
        }
        .cinemaScrollSurface()
        .marinerScreenBackground()
        .marinerDetailChrome()
        .task(id: seasonId) {
            await store.load(seasonId: seasonId, client: client)
        }
        .task(id: store.state.value?.season.id) {
            guard let season = store.state.value else { return }
            await relatedStore.load(season: season, client: client)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
            }
        }
        .onChange(of: relatedStore.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            LoadingStateView(label: strings.detail.loadingSeason)
        case let .failed(message):
            MarinerMessageView(
                title: strings.detail.couldNotLoadSeason,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: {
                    Task { await store.load(seasonId: seasonId, client: client, force: true) }
                }
            )
        case let .loaded(detail):
            SeasonDetailContent(
                detail: detail,
                episodes: store.episodes,
                hasMore: store.hasMore,
                isLoading: store.isLoading,
                isLoadingMore: store.isLoadingMore,
                episodesError: store.episodesError,
                loadMoreError: store.loadMoreError,
                refreshError: store.errorMessage,
                relatedStore: relatedStore,
                client: client,
                onRetryRefresh: {
                    Task { await store.load(seasonId: seasonId, client: client, force: true) }
                },
                onRetryRelated: {
                    Task {
                        guard let season = store.state.value else { return }
                        await relatedStore.load(season: season, client: client, force: true)
                    }
                },
                onRetryEpisodes: {
                    Task { await store.retryEpisodes(client: client) }
                },
                onLoadMore: {
                    Task { await store.loadMore(client: client) }
                }
            )
        }
    }
}

private struct SeasonDetailContent: View {
    @MarinerStrings private var strings
    let detail: SeasonDetail
    let episodes: [MediaItem]
    let hasMore: Bool
    let isLoading: Bool
    let isLoadingMore: Bool
    let episodesError: String?
    let loadMoreError: String?
    let refreshError: String?
    let relatedStore: RelatedTitlesStore
    let client: MarinerClient
    let onRetryRefresh: () -> Void
    let onRetryRelated: () -> Void
    let onRetryEpisodes: () -> Void
    let onLoadMore: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            if let refreshError {
                MarinerInlineErrorView(message: refreshError, retry: onRetryRefresh)
                    .padding(.horizontal, layout.density.screenMargin)
            }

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

            DetailSectionView(title: strings.detail.episodes) {
                if episodes.isEmpty {
                    if isLoading {
                        LoadingStateView(label: strings.common.loading)
                    } else if let episodesError {
                        MarinerInlineErrorView(message: episodesError, retry: onRetryEpisodes)
                    } else {
                        DetailCardView {
                            Text(strings.detail.noEpisodes)
                                .font(.subheadline)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        ForEach(episodes) { episode in
                            NavigationLink(value: AppRoute.player(episode.id)) {
                                EpisodeRowView(item: episode, client: client)
                                    .padding(.vertical, MarinerSpacing.sm)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(strings.playNamed(episode.displayTitle))
                        }

                        if let episodesError {
                            MarinerInlineErrorView(message: episodesError, retry: onRetryEpisodes)
                        } else if let loadMoreError {
                            MarinerInlineErrorView(message: loadMoreError, retry: onLoadMore)
                        } else if hasMore {
                            LoadMoreButton(isLoading: isLoadingMore, action: onLoadMore)
                                .frame(maxWidth: .infinity)
                                .padding(.top, MarinerSpacing.xs)
                        }
                    }
                }
            }

            TrailersSectionView(trailers: detail.trailers)

            CastCrewSectionView(cast: detail.cast, crew: detail.crew, client: client)

            RelatedTitlesSectionView(
                store: relatedStore,
                client: client,
                onRetry: onRetryRelated
            )
        }
    }
}
